//===- JeandleAnalysisUtils.cpp - Analysis utilities ----------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Analysis/Jeandle/JeandleAnalysisUtils.h"
#include "llvm/Analysis/LazyValueInfo.h"
#include "llvm/Analysis/SimplifyQuery.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/JavaType.h"
#include "llvm/IR/Jeandle/VMCallback.h"

using namespace llvm;

/// LazyValueInfo-backed null-edge oracle. This fork's getPredicateOnEdge
/// returns a Constant*: the constant result of the comparison, or nullptr when
/// unknown. Unknown answers false (the edge is kept) — only positive proof may
/// skip an edge. Pointer casts and aliases are stripped; a freeze is stripped
/// only when its operand is proven defined, so null proofs describe the
/// queried value even when it is produced by freezing poison.
bool LVINullEdgeOracle::operator()(Value *V, BasicBlock *FromBB,
                                   BasicBlock *ToBB) const {
  while (true) {
    V = V->stripPointerCastsAndAliases();
    if (auto *FI = dyn_cast<FreezeInst>(V)) {
      if (!jeandle::isProvenDefined(FI->getOperand(0)))
        break;
      V = FI->getOperand(0);
      continue;
    }
    break;
  }
  auto *PT = dyn_cast<PointerType>(V->getType());
  if (!PT)
    return false;

  // Structural fast path for the edge's own terminator: a conditional branch
  // on `icmp eq/ne TESTED, null` answers the query directly, for either
  // operand order and through pointer casts on the tested value — forms the
  // LVI query below does not reliably recover. A conclusive answer on the
  // tested edge is also final: the non-null side of a direct null test can
  // never be a null edge.
  if (auto *BI = dyn_cast<BranchInst>(FromBB->getTerminator()))
    if (BI->isConditional() && BI->getSuccessor(0) != BI->getSuccessor(1))
      if (auto *Cmp = dyn_cast<ICmpInst>(BI->getCondition()))
        if (Cmp->getPredicate() == ICmpInst::ICMP_EQ ||
            Cmp->getPredicate() == ICmpInst::ICMP_NE) {
          Value *Op0 = Cmp->getOperand(0);
          Value *Op1 = Cmp->getOperand(1);
          Value *Tested =
              isa<ConstantPointerNull>(Op0->stripPointerCastsAndAliases())
                  ? Op1
                  : (isa<ConstantPointerNull>(
                         Op1->stripPointerCastsAndAliases())
                         ? Op0
                         : nullptr);
          if (Tested && Tested->stripPointerCastsAndAliases() == V) {
            // eq: the true successor is the null side; ne: the false one.
            BasicBlock *NullBB = Cmp->getPredicate() == ICmpInst::ICMP_EQ
                                     ? BI->getSuccessor(0)
                                     : BI->getSuccessor(1);
            return NullBB == ToBB;
          }
        }

  Constant *C = LVI.getPredicateOnEdge(
      ICmpInst::ICMP_EQ, V, ConstantPointerNull::get(PT), FromBB, ToBB);
  return C && C->isOneValue();
}

bool llvm::isKnownNonNullAt(Value *Receiver, Instruction *Query,
                            DominatorTree &DT, const DataLayout &DL,
                            LazyValueInfo &LVI) {
  SimplifyQuery SQ(DL, &DT, nullptr, Query);
  if (isKnownNonZero(Receiver, SQ))
    return true;

  // ValueTracking bounds its search through uses for a dominating null check.
  // Query the existing block facts as well, so later frame-state uses cannot
  // hide the non-null edge that reaches this operation.
  auto *PtrTy = dyn_cast<PointerType>(Receiver->getType());
  if (!PtrTy)
    return false;
  auto *NonNull = dyn_cast_or_null<ConstantInt>(LVI.getPredicateAt(
      CmpInst::ICMP_NE, Receiver, ConstantPointerNull::get(PtrTy), Query,
      /*UseBlockValue=*/true));
  return NonNull && NonNull->isOne();
}

std::optional<bool> llvm::evaluateObjectCheck(Value *Obj, uintptr_t SuperKlass,
                                              Instruction *Context,
                                              DominatorTree &DT,
                                              LVINullEdgeOracle IsNullEdge) {
  const auto *CB = jeandle::getVMCallbacks();
  if (!CB || !CB->IsSubtype || !CB->IsInterface)
    return std::nullopt;
  if (CB->IsObjectKlass && CB->IsObjectKlass(SuperKlass))
    return true;

  jeandle::JavaType ObjType =
      jeandle::getJavaType(Obj, &DT, Context, IsNullEdge);
  if ((ObjType.isKnown() && CB->IsSubtype(ObjType.Klass, SuperKlass)) ||
      ObjType.Interfaces.contains(SuperKlass))
    return true;

  if (ObjType.isKnown() &&
      jeandle::areKlassesIncompatible(ObjType.Klass, ObjType.Exact, SuperKlass))
    return false;

  // Excluding X also excludes every subtype of X.
  for (uintptr_t Excluded : ObjType.ExcludedKlasses)
    if (CB->IsSubtype(SuperKlass, Excluded))
      return false;

  return std::nullopt;
}

uintptr_t llvm::getExactArrayComponentKlass(Value *Array, Instruction *Context,
                                            DominatorTree &DT,
                                            LVINullEdgeOracle IsNullEdge) {
  const auto *CB = jeandle::getVMCallbacks();
  if (!CB || !CB->ArrayElementKlass ||
      !isKnownNonNullAt(Array, Context, DT, Context->getDataLayout(),
                        IsNullEdge.LVI))
    return 0;
  jeandle::JavaType T = jeandle::getJavaType(Array, &DT, Context, IsNullEdge);
  return T.isKnown() && T.Exact ? CB->ArrayElementKlass(T.Klass) : 0;
}
