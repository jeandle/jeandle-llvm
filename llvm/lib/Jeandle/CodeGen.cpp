//===- CodeGen.cpp - Jeandle machine code generation ----------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/CodeGen/MachineFrameInfo.h"
#include "llvm/CodeGen/MachineFunctionPass.h"
#include "llvm/CodeGen/MachineRegisterInfo.h"
#include "llvm/CodeGen/Passes.h"
#include "llvm/CodeGen/TargetInstrInfo.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/Jeandle/Jeandle.h"

#ifdef JEANDLE_HAS_X86
#include "MCTargetDesc/X86BaseInfo.h"
#endif

using namespace llvm;

#ifdef JEANDLE_HAS_X86

namespace {

// Coalescing copies of the same zero into both a loop index and a Java
// int can leave the int in a 64-bit register class. Only the low half
// is defined and read, so a spill across a Java call should be 32 bits.
class NarrowX86Spills final : public MachineFunctionPass {
  static char ID;

public:
  NarrowX86Spills() : MachineFunctionPass(ID) {}
  StringRef getPassName() const override { return "Narrow x86 integer spills"; }

  void getAnalysisUsage(AnalysisUsage &AU) const override {
    AU.setPreservesCFG();
    MachineFunctionPass::getAnalysisUsage(AU);
  }

  bool runOnMachineFunction(MachineFunction &MF) override {
    auto &MRI = MF.getRegInfo();
    if (MF.getFunction().getParent()->getTargetTriple().getArch() !=
            Triple::x86_64 ||
        MF.getFunction().getCallingConv() != CallingConv::Hotspot_JIT ||
        !MF.getFrameInfo().hasCalls() || MRI.subRegLivenessEnabled())
      return false;

    auto *TII = MF.getSubtarget().getInstrInfo();
    auto *TRI = MF.getSubtarget().getRegisterInfo();
    auto *GR64 = TRI->getRegClass(X86::GR64RegClassID);
    auto *GR32 = TRI->getRegClass(X86::GR32RegClassID);
    bool Changed = false;
    for (unsigned I = 0; I < MRI.getNumVirtRegs(); ++I) {
      Register R = Register::index2VirtReg(I);
      if (MRI.reg_empty(R) || !GR64->hasSubClassEq(MRI.getRegClass(R)))
        continue;

      const TargetRegisterClass *RC = GR32;
      bool HasStore = false;
      for (MachineOperand &MO : MRI.reg_operands(R)) {
        MachineInstr &MI = *MO.getParent();
        if (MO.getSubReg() != X86::sub_32bit || MO.isImplicit() ||
            MO.isDebug() || MO.isTied() || (MO.isDef() && !MO.isUndef())) {
          RC = nullptr;
          break;
        }
        if (MI.isCopy())
          continue;
        auto *Constraint =
            MI.getRegClassConstraint(MO.getOperandNo(), TII, TRI);
        RC = Constraint ? TRI->getCommonSubClass(RC, Constraint) : nullptr;
        if (!RC)
          break;
        HasStore |= MI.getOpcode() == X86::MOV32mr && MI.getOperand(0).isFI();
      }
      if (!RC || !HasStore)
        continue;
      MRI.setRegClass(R, RC);
      for (MachineOperand &MO : MRI.reg_operands(R)) {
        MO.setSubReg(0);
        if (MO.isDef())
          MO.setIsUndef(false);
      }
      Changed = true;
    }
    return Changed;
  }
};

char NarrowX86Spills::ID;

// Fold a zero-based decode into the first field read on the non-null
// edge. The address must be the final and only use of the shifted value
// on this edge. On the other edge both representations are zero.
static bool foldDecode(MachineBasicBlock &NonNull, Register Wide,
                       unsigned Shift, const TargetRegisterInfo &TRI) {
  if (NonNull.pred_size() != 1 || NonNull.empty() || Wide == X86::RSP ||
      Shift == 0 || Shift > 3)
    return false;
  MachineInstr &Read = NonNull.front();
  if (!Read.mayLoad() || Read.mayStore() || Read.isPseudo() ||
      Read.getDesc().getNumDefs() > 1)
    return false;
  const MCInstrDesc &Desc = Read.getDesc();
  int Mem = X86II::getMemoryOperandNo(Desc.TSFlags);
  if (Mem < 0)
    return false;
  Mem += X86II::getOperandBias(Desc);
  MachineOperand &Base = Read.getOperand(Mem + X86::AddrBaseReg);
  MachineOperand &Index = Read.getOperand(Mem + X86::AddrIndexReg);
  MachineOperand &Scale = Read.getOperand(Mem + X86::AddrScaleAmt);
  if (!Base.isReg() || Base.getReg() != Wide || !Base.isKill() ||
      !Index.isReg() || Index.getReg() || Scale.getImm() != 1 ||
      !Read.getOperand(Mem + X86::AddrDisp).isImm() ||
      Read.getOperand(Mem + X86::AddrSegmentReg).getReg())
    return false;
  // An implicit definition of the same register by the load is fine.
  for (MachineOperand &MO : Read.uses())
    if (&MO != &Base && MO.isReg() && MO.isUse() && MO.getReg() &&
        TRI.regsOverlap(MO.getReg(), Wide))
      return false;

  Index.setReg(Wide);
  Index.setIsKill(true);
  Index.setIsRenamable(Base.isRenamable());
  Scale.setImm(1 << Shift);
  Base.setIsKill(false);
  Base.setIsRenamable(false);
  Base.setReg(X86::NoRegister);
  return true;
}

// A 32-bit load defines a zero-extended register on x86-64. The equality
// test can use either width, but only the full register matches a memory
// address in ImplicitNullChecks. Leave all fault and recovery decisions to
// that pass, and keep an ordinary Java null branch in its narrow form.
static bool prepareNullCheck(MachineBasicBlock &BB, const TargetInstrInfo &TII,
                             const TargetRegisterInfo &TRI) {
  if (BB.succ_size() != 2 || !BB.getNextNode() ||
      any_of(BB.successors(), [](const MachineBasicBlock *Succ) {
        return Succ->isLiveIn(X86::EFLAGS);
      }))
    return false;
  auto Branch = BB.getLastNonDebugInstr();
  if (Branch == BB.end() || Branch == BB.begin() ||
      Branch->getOpcode() != X86::JCC_1 || Branch != BB.getFirstTerminator() ||
      !Branch->getOperand(0).isMBB() ||
      Branch->getOperand(0).getMBB() == BB.getNextNode() ||
      !BB.isSuccessor(BB.getNextNode()))
    return false;
  int64_t Cond = Branch->getOperand(1).getImm();
  if (Cond != X86::COND_E && Cond != X86::COND_NE)
    return false;
  auto Test = std::prev(Branch);
  bool Narrow = Test->getOpcode() == X86::TEST32rr;
  if ((!Narrow && Test->getOpcode() != X86::TEST64rr) || Test == BB.begin() ||
      !Test->getOperand(0).isIdenticalTo(Test->getOperand(1)))
    return false;
  bool Implicit =
      BB.getBasicBlock() && BB.getBasicBlock()->getTerminator()->getMetadata(
                                LLVMContext::MD_make_implicit);
  if (Narrow && !Implicit)
    return false;
  auto Def = std::prev(Test);
  MachineInstr *Shift = nullptr;
  if (!Narrow) {
    if (Def == BB.begin() || Def->getOpcode() != X86::SHL64ri)
      return false;
    Shift = &*Def;
    --Def;
  }
  if (Def->getOpcode() != X86::MOV32rm)
    return false;
  Register Low = Def->getOperand(0).getReg();
  Register Wide = TRI.getMatchingSuperReg(Low, X86::sub_32bit,
                                          TRI.getRegClass(X86::GR64RegClassID));
  if (!Wide || !Def->definesRegister(Wide, &TRI) ||
      Test->getOperand(0).getReg() != (Narrow ? Low : Wide))
    return false;

  if (Shift) {
    auto *NonNull =
        Cond == X86::COND_E ? BB.getNextNode() : Branch->getOperand(0).getMBB();
    if (Shift->getOperand(0).getReg() != Wide ||
        Shift->getOperand(1).getReg() != Wide ||
        !foldDecode(*NonNull, Wide, Shift->getOperand(2).getImm(), TRI))
      return false;
    Shift->eraseFromParent();
  }

  Test->setDesc(TII.get(Implicit ? X86::TEST64rr : X86::TEST32rr));
  Test->getOperand(0).setReg(Implicit ? Wide : Low);
  Test->getOperand(1).setReg(Implicit ? Wide : Low);
  return true;
}

class PrepareX86OopChecks final : public MachineFunctionPass {
  static char ID;

public:
  PrepareX86OopChecks() : MachineFunctionPass(ID) {}
  StringRef getPassName() const override { return "Prepare x86 oop checks"; }

  void getAnalysisUsage(AnalysisUsage &AU) const override {
    AU.setPreservesCFG();
    MachineFunctionPass::getAnalysisUsage(AU);
  }

  bool runOnMachineFunction(MachineFunction &MF) override {
    const Function &F = MF.getFunction();
    if (!MF.getProperties().hasTracksLiveness() ||
        F.getParent()->getTargetTriple().getArch() != Triple::x86_64 ||
        F.getCallingConv() != CallingConv::Hotspot_JIT ||
        !MF.getRegInfo().tracksLiveness() ||
        !F.hasFnAttribute(jeandle::Attribute::UseCompressedOops))
      return false;
    bool Changed = false;
    for (MachineBasicBlock &BB : MF)
      Changed |= prepareNullCheck(BB, *MF.getSubtarget().getInstrInfo(),
                                  *MF.getSubtarget().getRegisterInfo());
    return Changed;
  }
};

char PrepareX86OopChecks::ID;

} // namespace
#endif

void jeandle::CodeGenPassManager::add(Pass *P) {
#ifdef JEANDLE_HAS_X86
  if (P->getPassID() == &MachineSchedulerID)
    legacy::PassManager::add(new NarrowX86Spills());
  if (P->getPassID() == &ImplicitNullChecksID)
    legacy::PassManager::add(new PrepareX86OopChecks());
#endif
  legacy::PassManager::add(P);
}
