//===- JeandleRuntimeMemoryAA.cpp - Runtime effects -----------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Analysis/Jeandle/JeandleRuntimeMemoryAA.h"
#include "llvm/IR/DataLayout.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/GlobalVariable.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/Operator.h"
#include "llvm/IR/Type.h"

using namespace llvm;

AnalysisKey JeandleRuntimeMemoryAA::Key;

static bool hasNoHeapWritesContract(const CallBase *Call) {
  const Function *Callee = Call->getCalledFunction();
  if (!isa<CallInst>(Call) || !Callee || Call->hasOperandBundles() ||
      Call->getCallingConv() != CallingConv::Hotspot_JIT ||
      Callee->getCallingConv() != CallingConv::Hotspot_JIT ||
      Call->getFunctionType() != Callee->getFunctionType() ||
      !Callee->getReturnType()->isVoidTy() || Callee->isVarArg() ||
      !Callee->hasFnAttribute(Attribute::NoUnwind) ||
      !Callee->hasFnAttribute("gc-leaf-function"))
    return false;

  Attribute Writes = Callee->getFnAttribute(jeandle::Attribute::JavaHeapWrite);
  if (!Writes.isStringAttribute() || Writes.getValueAsString() != "none")
    return false;

  // The audited wrappers accept one oop/slot, or a slot and an oop. Do not
  // extend the ABI to arbitrary native runtime entries using this attribute.
  if (Callee->arg_size() < 1 || Callee->arg_size() > 2)
    return false;
  for (const Argument &Arg : Callee->args())
    if (!jeandle::isWideOopType(Arg.getType()))
      return false;
  return true;
}

// A reference parameter of a Java method, not a generic AS1 pointer that a
// runtime entry receives.
static bool isJavaReferenceParameter(const Value *V) {
  const auto *Arg = dyn_cast<Argument>(V);
  if (!Arg || Arg->getParent()->getCallingConv() != CallingConv::Hotspot_JIT ||
      !Arg->getParent()->hasFnAttribute(jeandle::Attribute::JavaMethod))
    return false;
  Attribute Klass = Arg->getParent()->getAttributes().getParamAttr(
      Arg->getArgNo(), jeandle::Attribute::JavaKlass);
  uint64_t KlassID;
  return Klass.isStringAttribute() &&
         !Klass.getValueAsString().getAsInteger(10, KlassID) && KlassID != 0;
}

// The first argument of an OSR entry is the buffer that holds the locals and
// monitors of the frame the entry resumes.
static bool isOSREntryBuffer(const Value *V) {
  const auto *Arg = dyn_cast<Argument>(V);
  return Arg && Arg->getArgNo() == 0 &&
         Arg->getParent()->hasFnAttribute(jeandle::Attribute::OSREntry);
}

// Longest chain of offsets, and of references followed, in a proof.
static constexpr unsigned MaxProofDepth = 8;

// The pointer a location is derived from through inbounds GEPs, or nullptr.
// Java instance fields and array elements use inbounds GEPs. AS1 alone is
// insufficient: Unsafe can form native addresses and arbitrary offsets.
static const Value *stripInboundsGEPs(const Value *V) {
  unsigned Depth = 0;
  while (const auto *GEP = dyn_cast<GEPOperator>(V)) {
    if (!GEP->isInBounds() || ++Depth > MaxProofDepth)
      return nullptr;
    V = GEP->getPointerOperand();
  }
  return V;
}

// A reference that unswitching froze to compare it with null.
static const Value *stripFreeze(const Value *V) {
  if (!V)
    return nullptr;
  while (const auto *Fr = dyn_cast<FreezeInst>(V))
    V = Fr->getOperand(0);
  return V;
}

static bool isProvenHeapLocation(const MemoryLocation &Loc,
                                 const DataLayout &DL, unsigned Depth);

// The location a reference is read from is proven, or is a slot of the buffer
// an OSR entry resumes from, which holds the references of the live frame.
static bool isProvenJavaReferenceSource(const LoadInst &Load,
                                        const DataLayout &DL, unsigned Depth) {
  MemoryLocation Loc = MemoryLocation::get(&Load);
  if (isProvenHeapLocation(Loc, DL, Depth))
    return true;
  const Value *Root = stripFreeze(stripInboundsGEPs(Loc.Ptr));
  return Root && isOSREntryBuffer(Root);
}

// Depth is the number of references the proof has followed to reach Loc.
static bool isProvenHeapLocation(const MemoryLocation &Loc,
                                 const DataLayout &DL, unsigned Depth) {
  if (!Loc.Ptr || !Loc.Size.hasValue())
    return false;

  // An oop handle is a VM slot that holds one Java reference and that the
  // collector updates in place. Only the reference itself is located there:
  // a part of it would not be relocated.
  if (const auto *Slot = dyn_cast<GlobalVariable>(Loc.Ptr->stripPointerCasts()))
    if (jeandle::parseOopHandleId(Slot->getName()).has_value())
      return jeandle::isWideOopType(Slot->getValueType()) &&
             Loc.Size == DL.getPointerTypeSize(Slot->getValueType());

  if (!jeandle::isWideOopType(Loc.Ptr->getType()))
    return false;

  // Keep the provenance proof small, without VM callback queries.
  const Value *Root = stripFreeze(stripInboundsGEPs(Loc.Ptr));
  if (!Root)
    return false;

  // A reference is a Java reference parameter, or a reference that was read
  // from a proven location. Allocation results, casts from native addresses
  // and PHIs require further provenance reasoning and deliberately remain
  // conservative here. Java initializes every reference it lets a program
  // read, so a reference is never poison and a frozen reference is the
  // reference itself.
  if (isJavaReferenceParameter(Root))
    return true;
  if (const auto *Cast = dyn_cast<AddrSpaceCastInst>(Root)) {
    // A decoded narrow reference field.
    if (!jeandle::isNarrowOopType(Cast->getSrcTy()))
      return false;
    Root = stripFreeze(Cast->getOperand(0));
  }
  const auto *Load = dyn_cast<LoadInst>(Root);
  return Load && Depth < MaxProofDepth &&
         isProvenJavaReferenceSource(*Load, DL, Depth + 1);
}

ModRefInfo JeandleRuntimeMemoryAAResult::getModRefInfo(
    const CallBase *Call, const MemoryLocation &Loc, AAQueryInfo &) {
  // A poll lets the VM run a collection. The collector relocates the references
  // that are live across the poll and keeps the Java heap consistent with them,
  // so compiled code observes the heap as it was: the poll reads it. Native
  // memory, which the VM may change, keeps the conservative answer.
  if (isProvenHeapLocation(Loc, DL, 0) &&
      (hasNoHeapWritesContract(Call) || jeandle::isSafepointPoll(*Call)))
    return ModRefInfo::Ref;
  return ModRefInfo::ModRef;
}
