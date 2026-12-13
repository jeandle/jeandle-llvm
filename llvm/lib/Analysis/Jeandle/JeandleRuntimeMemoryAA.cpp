//===- JeandleRuntimeMemoryAA.cpp - Runtime effects -----------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Analysis/Jeandle/JeandleRuntimeMemoryAA.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/Operator.h"

using namespace llvm;

AnalysisKey JeandleRuntimeMemoryAA::Key;

static bool hasNoHeapWritesContract(const CallBase *Call) {
  const Function *Callee = Call->getCalledFunction();
  if (!isa<CallInst>(Call) || !Callee || Call->hasOperandBundles() ||
      Call->getCallingConv() != CallingConv::Hotspot_JIT ||
      Callee->getCallingConv() != CallingConv::Hotspot_JIT ||
      Call->getFunctionType() != Callee->getFunctionType() ||
      Callee->isVarArg() || !Callee->hasFnAttribute(Attribute::NoUnwind) ||
      !Callee->hasFnAttribute("gc-leaf-function"))
    return false;

  Attribute Writes = Callee->getFnAttribute(jeandle::Attribute::JavaHeapWrite);
  if (!Writes.isStringAttribute() || Writes.getValueAsString() != "none")
    return false;

  // A subtype search can write the Klass cache, never the Java heap.
  if (!Callee->getReturnType()->isVoidTy()) {
    auto Kind = jeandle::getJavaTypeCheckKind(Call);
    return Kind == jeandle::JavaTypeCheckKind::NullableObject ||
           Kind == jeandle::JavaTypeCheckKind::ArrayComponent;
  }

  // The audited wrappers accept one oop/slot, or a slot and an oop. Do not
  // extend the ABI to arbitrary native runtime entries using this attribute.
  if (Callee->arg_size() < 1 || Callee->arg_size() > 2)
    return false;
  for (const Argument &Arg : Callee->args())
    if (!jeandle::isWideOopType(Arg.getType()))
      return false;
  return true;
}

static bool isProvenHeapLocation(const MemoryLocation &Loc) {
  if (!Loc.Ptr || !Loc.Size.hasValue() ||
      !jeandle::isWideOopType(Loc.Ptr->getType()))
    return false;

  // Java instance fields and array elements use inbounds GEPs. AS1 alone is
  // insufficient: Unsafe can form native addresses and arbitrary offsets.
  // Keep a small, stateless provenance proof, with no type/VM callback queries.
  const Value *Root = Loc.Ptr;
  unsigned Depth = 0;
  while (const auto *GEP = dyn_cast<GEPOperator>(Root)) {
    if (!GEP->isInBounds() || ++Depth > 8)
      return false;
    Root = GEP->getPointerOperand();
  }

  // These are Java reference parameters, not generic AS1 runtime pointers.
  // Loaded oops, allocation results, casts and PHIs require further provenance
  // reasoning and deliberately remain conservative here.
  const auto *Arg = dyn_cast<Argument>(Root);
  if (!Arg || Arg->getParent()->getCallingConv() != CallingConv::Hotspot_JIT ||
      !Arg->getParent()->hasFnAttribute(jeandle::Attribute::JavaMethod))
    return false;
  Attribute Klass = Arg->getParent()->getAttributes().getParamAttr(
      Arg->getArgNo(), jeandle::Attribute::JavaKlass);
  uint64_t KlassID;
  return Klass.isStringAttribute() &&
         !Klass.getValueAsString().getAsInteger(10, KlassID) && KlassID != 0;
}

ModRefInfo JeandleRuntimeMemoryAAResult::getModRefInfo(
    const CallBase *Call, const MemoryLocation &Loc, AAQueryInfo &) {
  if (hasNoHeapWritesContract(Call) && isProvenHeapLocation(Loc))
    return ModRefInfo::Ref;
  return ModRefInfo::ModRef;
}
