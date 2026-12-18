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
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/DataLayout.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/GCStrategy.h"
#include "llvm/IR/Jeandle/JavaType.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/Support/CommandLine.h"

using namespace llvm;

static cl::opt<bool> VectorizeUnordered(
    "jeandle-vectorize-unordered", cl::Hidden, cl::init(true),
    cl::desc("Allow Jeandle to widen unordered atomic loads and stores "
             "of non-oop values into non-atomic vector accesses"));

static bool isJeandleFunction(const Function &F) {
  return F.getCallingConv() == CallingConv::Hotspot_JIT ||
         (F.hasGC() && jeandle::isJeandleGC(F.getGC())) ||
         jeandle::isJeandleJavaMethod(F);
}

static bool usesOopData(const Instruction &I) {
  if (jeandle::isJavaOopType(I.getType()->getScalarType()))
    return true;
  return isa<StoreInst, CastInst, CmpInst>(I) &&
         jeandle::isJavaOopType(I.getOperand(0)->getType()->getScalarType());
}

bool llvm::jeandle::isOopInstruction(const Instruction &I) {
  return usesOopData(I) && isJeandleFunction(*I.getFunction());
}

bool llvm::jeandle::canVectorizeAddress(const Instruction &LoadOrStore) {
  Type *AddressTy = getLoadStorePointerOperand(&LoadOrStore)->getType();
  return !isJavaOopType(AddressTy) ||
         !isJeandleFunction(*LoadOrStore.getFunction());
}

bool llvm::jeandle::canWidenUnordered(const Instruction &I) {
  return VectorizeUnordered && isJeandleFunction(*I.getFunction()) &&
         !usesOopData(I);
}

// A heap pointer induction can stay scalar when both the current and next
// pointers are only used as bases of contiguous primitive accesses. Check
// both sides of the recurrence, including uses outside the loop.
static bool isPrimitiveAddressInduction(const PHINode &Phi, const Loop &L) {
  if (!jeandle::isWideOopType(Phi.getType()) || !L.isInnermost() ||
      Phi.getParent() != L.getHeader() || Phi.getNumIncomingValues() != 2)
    return false;

  const BasicBlock *Preheader = L.getLoopPreheader();
  const BasicBlock *Latch = L.getLoopLatch();
  if (!Preheader || !Latch ||
      !L.isLoopInvariant(Phi.getIncomingValueForBlock(Preheader)))
    return false;

  const auto *Next =
      dyn_cast<GetElementPtrInst>(Phi.getIncomingValueForBlock(Latch));
  if (!Next || Next->getPointerOperand() != &Phi || !L.contains(Next))
    return false;

  const DataLayout &DL = Phi.getDataLayout();
  APInt Step(DL.getIndexTypeSizeInBits(Phi.getType()), 0);
  if (!Next->accumulateConstantOffset(DL, Step))
    return false;

  // Each value has one use in the recurrence. Require an actual access.
  if (Phi.hasOneUse() && Next->hasOneUse())
    return false;

  const Use &Base =
      Next->getOperandUse(GetElementPtrInst::getPointerOperandIndex());
  const Use &Backedge = Phi.getOperandUse(Phi.getBasicBlockIndex(Latch));
  auto IsAddressUse = [&](const Use &U) {
    if (&U == &Base || &U == &Backedge)
      return true;

    // A predicated access may materialize a vector of per-lane addresses
    // during scalarization. Only allow unconditional accesses in the header.
    const auto *I = dyn_cast<Instruction>(U.getUser());
    if (!I || I->getParent() != L.getHeader() ||
        getLoadStorePointerOperand(I) != U.get())
      return false;

    Type *Ty = getLoadStoreType(I);
    if (!Ty->isIntegerTy(8) && !Ty->isIntegerTy(16) && !Ty->isIntegerTy(32) &&
        !Ty->isIntegerTy(64) && !Ty->isFloatTy() && !Ty->isDoubleTy())
      return false;
    return Step.abs() == DL.getTypeStoreSize(Ty).getFixedValue();
  };
  return all_of(Phi.uses(), IsAddressUse) && all_of(Next->uses(), IsAddressUse);
}

bool llvm::jeandle::canVectorizeLoop(const Loop &L, bool &HasUnorderedAccess) {
  HasUnorderedAccess = false;
  if (!isJeandleFunction(*L.getHeader()->getParent()))
    return true;

  for (const BasicBlock *BB : L.blocks()) {
    for (const Instruction &I : *BB) {
      // Contiguous primitive accesses use a scalar heap address. Check
      // gather/scatter separately when choosing a widening strategy.
      if (!isa<GetElementPtrInst>(I) && usesOopData(I)) {
        const auto *Phi = dyn_cast<PHINode>(&I);
        if (!Phi || !isPrimitiveAddressInduction(*Phi, L))
          return false;
      }

      // LAA can skip ordering checks for parallel loops. Enforce the
      // Jeandle access policy independently of parallel access metadata.
      if (const auto *Load = dyn_cast<LoadInst>(&I)) {
        if (!Load->isUnordered())
          return false;
        HasUnorderedAccess |= Load->isAtomic();
      } else if (const auto *Store = dyn_cast<StoreInst>(&I)) {
        if (!Store->isUnordered())
          return false;
        HasUnorderedAccess |= Store->isAtomic();
      }
    }
  }
  return !HasUnorderedAccess || VectorizeUnordered;
}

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
