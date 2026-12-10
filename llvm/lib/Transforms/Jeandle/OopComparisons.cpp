//===- OopComparisons.cpp - Compare Java object references ----------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/TargetLibraryInfo.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/OopCast.h"
#include "llvm/Transforms/Jeandle/ExpandNarrowOopCast.h"
#include "llvm/Transforms/Jeandle/NarrowOopDeopt.h"
#include "llvm/Transforms/Utils/Local.h"

using namespace llvm;
using namespace llvm::jeandle;

// Keep the wide register available to ImplicitNullChecks. A deopt block can
// also accept a failed speculative branch, so check the null edge of a direct
// comparison. For combined guards, trace their boolean inputs once per method.
void llvm::collectImplicitOopChecks(Function &F,
                                    SmallPtrSetImpl<Value *> &Checks) {
  auto AllowsImplicitCheck = [](BasicBlock *BB) {
    auto *Deopt = BB->getTerminatingDeoptimizeCall();
    return Deopt && Deopt->hasFnAttr(jeandle::Metadata::ImplicitNullCheck);
  };
  SmallVector<Value *, 8> Pending;
  for (BasicBlock &BB : F) {
    auto *Br = dyn_cast<BranchInst>(BB.getTerminator());
    if (!Br || !Br->isConditional())
      continue;
    Value *Cond = Br->getCondition();
    if (Br->getMetadata(LLVMContext::MD_make_implicit)) {
      Pending.push_back(Cond);
      continue;
    }
    if (auto *Cmp = dyn_cast<ICmpInst>(Cond);
        Cmp && Cmp->isEquality() &&
        Cmp->getOperand(0)->getType()->isPointerTy()) {
      if ((isa<ConstantPointerNull>(Cmp->getOperand(0)) ||
           isa<ConstantPointerNull>(Cmp->getOperand(1))) &&
          AllowsImplicitCheck(
              Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_NE)))
        Pending.push_back(Cond);
      continue;
    }
    if (any_of(Br->successors(), AllowsImplicitCheck))
      Pending.push_back(Cond);
  }
  while (!Pending.empty()) {
    Value *V = Pending.pop_back_val();
    auto *I = dyn_cast<Instruction>(V);
    if (!I || !Checks.insert(I).second || isa<CallBase>(I))
      continue;
    for (Value *In : I->operands())
      if (In->getType()->isIntegerTy(1))
        Pending.push_back(In);
  }
}

namespace {

AddrSpaceCastInst *getOopCast(Value *V) {
  auto *Cast = dyn_cast<AddrSpaceCastInst>(V);
  if (!Cast || !isOopCast(Cast->getSrcTy(), Cast->getDestTy()) ||
      !isJavaOopBase(Cast->getOperand(0)))
    return nullptr;
  return Cast;
}

// A use by a PHI occurs on its incoming edge. The branch's non-null edge
// must dominate the insertion point, even when the successor has other preds.
BasicBlock *getDecodeBlock(AddrSpaceCastInst &Cast, ICmpInst &Cmp,
                           FunctionAnalysisManager &FAM) {
  if (!isWideOopType(Cast.getType()))
    return nullptr;
  for (User *U : Cmp.users()) {
    auto *Br = dyn_cast<BranchInst>(U);
    if (!Br || Br->getParent() != Cast.getParent())
      continue;
    BasicBlock *Dest =
        Br->getSuccessor(Cmp.getPredicate() == ICmpInst::ICMP_EQ);
    if (Dest == Cast.getParent() || Dest->isEHPad())
      continue;
    Function &F = *Cast.getFunction();
    auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
    auto &LI = FAM.getResult<LoopAnalysis>(F);
    if (LI.getLoopFor(Dest) != LI.getLoopFor(Cast.getParent()) ||
        !DT.dominates(BasicBlockEdge(Br->getParent(), Dest), Dest))
      continue;
    if (all_of(Cast.uses(), [&](Use &Other) {
          auto *User = cast<Instruction>(Other.getUser());
          if (User == &Cmp)
            return true;
          auto *Phi = dyn_cast<PHINode>(User);
          BasicBlock *UseBB =
              Phi ? Phi->getIncomingBlock(Other) : User->getParent();
          return DT.dominates(Dest, UseBB);
        }))
      return Dest;
  }
  return nullptr;
}

using DeoptRewrites = SmallVector<std::pair<Use *, Value *>, 4>;

// Extending the narrow live range across a safepoint is profitable only if
// the wide root can die there. Inspect a bounded single-entry path, including
// the ordinary continuation of an invoke. Do not guess at joins or loops.
bool canCompareNarrow(AddrSpaceCastInst &Cast, ICmpInst &Cmp,
                      FunctionAnalysisManager &FAM, NarrowOopDeoptSlots &Slots,
                      DeoptRewrites &Rewrites) {
  if (Cast.hasOneUse())
    return true;
  SmallPtrSet<CallBase *, 4> Calls;
  CallBase *First = nullptr;
  Instruction *I = &Cmp;
  for (unsigned Budget = 64; I != &Cast; --Budget) {
    if (!Budget)
      return false;
    if (Instruction *Prev = I->getPrevNode())
      I = Prev;
    else if (BasicBlock *Pred = I->getParent()->getSinglePredecessor())
      I = Pred->getTerminator();
    else
      return false;
    if (auto *Call = dyn_cast<CallBase>(I))
      if (!callsGCLeafFunction(
              Call, FAM.getResult<TargetLibraryAnalysis>(*Cmp.getFunction()))) {
        Calls.insert(Call);
        First = Call;
      }
  }
  if (!First)
    return true;

  for (Use &U : Cast.uses()) {
    if (U.getUser() == &Cmp)
      continue;
    auto *Call = dyn_cast<CallBase>(U.getUser());
    if (!Call)
      return false;
    // Arguments to the first call do not keep the caller's wide value live
    // across it. Arguments to any later call do.
    if (Call == First && Call->isArgOperand(&U))
      continue;
    if (!Slots.contains(U))
      return false;
    if (!Calls.contains(Call)) {
      // A guard on the path to the comparison can deopt with the same local
      // or stack operand. Keep the narrow range on that path and its immediate
      // exits, rather than extending it through a detour or around a loop.
      BasicBlock *Exit = Call->getParent();
      if (Exit->getTerminatingDeoptimizeCall() != Call)
        return false;
      auto &DT = FAM.getResult<DominatorTreeAnalysis>(*Cmp.getFunction());
      if (!DT.dominates(First, Call) ||
          !all_of(predecessors(Exit), [&](BasicBlock *Pred) {
            return Pred != Cmp.getParent() &&
                   DT.dominates(Pred, Cmp.getParent());
          }))
        return false;
    }
    Rewrites.emplace_back(&U, Cast.getOperand(0));
  }
  return true;
}

bool foldComparison(ICmpInst &Cmp,
                    const SmallPtrSetImpl<Value *> &ImplicitChecks,
                    FunctionAnalysisManager &FAM, NarrowOopDeoptSlots &Slots) {
  if (!Cmp.isEquality() || !isJavaOopType(Cmp.getOperand(0)->getType()))
    return false;
  Value *L = Cmp.getOperand(0), *R = Cmp.getOperand(1);
  if (isa<ConstantPointerNull>(L))
    std::swap(L, R);
  auto *Left = getOopCast(L);
  if (!Left)
    return false;
  auto *Right = getOopCast(R);
  if (!isa<ConstantPointerNull>(R) &&
      !(Right && isWideOopType(Left->getType())))
    return false;
  if (!Right && ImplicitChecks.contains(&Cmp))
    return false;

  DeoptRewrites Rewrites;
  if (Right &&
      (!canCompareNarrow(*Left, Cmp, FAM, Slots, Rewrites) ||
       (Right != Left && !canCompareNarrow(*Right, Cmp, FAM, Slots, Rewrites))))
    return false;
  BasicBlock *DecodeBlock = nullptr;
  if (!Right && !Left->hasOneUse()) {
    DecodeBlock = getDecodeBlock(*Left, Cmp, FAM);
    if (!DecodeBlock)
      return false;
  }
  for (auto [Slot, Narrow] : Rewrites)
    Slots.narrow(*Slot, Narrow);
  Value *Source = Left->getOperand(0);
  Cmp.setOperand(0, Source);
  Cmp.setOperand(1, Right ? Right->getOperand(0)
                          : ConstantPointerNull::get(
                                cast<PointerType>(Source->getType())));
  Cmp.setSameSign(false);
  if (DecodeBlock)
    Left->moveBefore(*DecodeBlock, DecodeBlock->getFirstInsertionPt());
  if (Right && Right != Left && Right->use_empty())
    Right->eraseFromParent();
  if (Left->use_empty())
    Left->eraseFromParent();
  return true;
}

} // namespace

PreservedAnalyses OopComparisons::run(Module &M, ModuleAnalysisManager &MAM) {
  if (!moduleUsesCompressedOops(M))
    return PreservedAnalyses::all();
  auto &FAM = MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();
  bool Changed = false;
  for (Function &F : M) {
    if (F.isDeclaration())
      continue;
    SmallVector<ICmpInst *, 8> Candidates;
    for (Instruction &I : instructions(F))
      if (auto *Cmp = dyn_cast<ICmpInst>(&I);
          Cmp && Cmp->isEquality() &&
          (isa<AddrSpaceCastInst>(Cmp->getOperand(0)) ||
           isa<AddrSpaceCastInst>(Cmp->getOperand(1))))
        Candidates.push_back(Cmp);
    if (Candidates.empty())
      continue;
    SmallPtrSet<Value *, 16> ImplicitChecks;
    collectImplicitOopChecks(F, ImplicitChecks);
    NarrowOopDeoptSlots Slots;
    bool FunctionChanged = false;
    for (ICmpInst *Cmp : Candidates)
      FunctionChanged |= foldComparison(*Cmp, ImplicitChecks, FAM, Slots);
    if (FunctionChanged) {
      PreservedAnalyses PA;
      PA.preserveSet<CFGAnalyses>();
      FAM.invalidate(F, PA);
      Changed = true;
    }
  }
  if (!Changed)
    return PreservedAnalyses::all();
  PreservedAnalyses PA;
  PA.preserve<FunctionAnalysisManagerModuleProxy>();
  PA.preserveSet<AllAnalysesOn<Function>>();
  return PA;
}
