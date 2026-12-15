//===- SafepointCoverageVerifier.cpp - Safepoint Coverage Check -----------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
///
/// Every Java loop must reach a safepoint on every backedge path or have
/// a finite bound accepted by the poll elimination policy. Native scans
/// explicitly marked by a leaf template are internal to a single operation.
/// Strip-mined inner loops require a current numerical
/// or counted-clamp proof as well as a poll on their outer backedge.
///
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/SafepointCoverageVerifier.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/LazyValueInfo.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/ConstantRange.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Debug.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"

using namespace llvm;
using namespace llvm::PatternMatch;

#define DEBUG_TYPE "safepoint-coverage-verifier"

using jeandle::SafepointCoverageCheck;

namespace {

static cl::opt<SafepointCoverageCheck> CoverageCheck(
    "jeandle-verify-safepoint-coverage",
    cl::values(clEnumValN(SafepointCoverageCheck::Off, "off",
                          "Do not run the safepoint coverage verifier"),
               clEnumValN(SafepointCoverageCheck::Warn, "warn",
                          "Report all coverage violations without aborting"),
               clEnumValN(SafepointCoverageCheck::Fatal, "fatal",
                          "Abort the compile on any coverage violation")),
#ifndef NDEBUG
    cl::init(SafepointCoverageCheck::Fatal),
#else
    cl::init(SafepointCoverageCheck::Off),
#endif
    cl::desc("Check loop safepoint coverage. Explicit warn or fatal also "
             "checks lowered polls after O3."));

// The current iteration must pass a servicing call or a fully lowered poll
// before reaching each specified edge. Stop at the header even for a loop
// whose poll is in a predecessor from the previous iteration.
bool coveredBefore(Loop &L, ArrayRef<BasicBlock *> Ends,
                   jeandle::SafepointWorkBudget &Work) {
  SmallVector<BasicBlock *> Pending(Ends);
  SmallPtrSet<BasicBlock *, 16> Seen;
  while (!Pending.empty()) {
    BasicBlock *BB = Pending.pop_back_val();
    if (!Seen.insert(BB).second)
      continue;
    if (!Work.spend(BB->size() + pred_size(BB) + 1))
      return false;
    if (llvm::any_of(*BB, jeandle::isSafepoint) ||
        jeandle::getLoweredSafepointPoll(*BB))
      continue;
    if (BB == L.getHeader())
      return false;
    for (BasicBlock *Pred : predecessors(BB)) {
      if (!L.contains(Pred))
        return false;
      Pending.push_back(Pred);
    }
  }
  return true;
}

// Natural backedges have been checked individually, including their trip
// bounds. After cutting those edges and blocks that service requests, a
// remaining cycle has neither a natural-loop proof nor a safepoint.
bool coversIrreducibleCycles(ReversePostOrderTraversal<const Function *> &RPO,
                             DominatorTree &DT, bool AfterLowering,
                             jeandle::SafepointWorkBudget &Work) {
  DenseMap<const BasicBlock *, unsigned> InDegree;
  for (const BasicBlock *BB : RPO) {
    if (!Work.spend(BB->size() + succ_size(BB) + pred_size(BB) + 1))
      return false;
    if (!llvm::any_of(*BB, jeandle::isSafepoint) &&
        !(AfterLowering && jeandle::getLoweredSafepointPoll(*BB)))
      InDegree.try_emplace(BB, 0);
  }
  SmallVector<const BasicBlock *> Ready;
  for (auto &[BB, Degree] : InDegree) {
    Degree = llvm::count_if(predecessors(BB), [&](const BasicBlock *Pred) {
      return InDegree.contains(Pred) && !DT.dominates(BB, Pred);
    });
    if (!Degree)
      Ready.push_back(BB);
  }
  size_t Visited = 0;
  while (!Ready.empty()) {
    const BasicBlock *BB = Ready.pop_back_val();
    ++Visited;
    for (const BasicBlock *Succ : successors(BB)) {
      auto It = InDegree.find(Succ);
      if (It != InDegree.end() && !DT.dominates(Succ, BB) && --It->second == 0)
        Ready.push_back(Succ);
    }
  }
  return Visited == InDegree.size();
}

// O3 may fold the inner and outer budget loops into a single loop with a
// PHI that resets the counter after a poll. Check the values on every incoming
// edge, including that every reset is covered. A poll on a sibling edge is
// immaterial. All non-reset edges must pass the very same continuation test.
bool hasPollingCounter(Loop &L, DominatorTree &DT,
                       jeandle::SafepointWorkBudget &Work) {
  if (!jeandle::isStripMiningEnabled())
    return false;
  auto *Header = L.getHeader();
  for (PHINode &Phi : Header->phis()) {
    if (!Phi.getType()->isIntegerTy())
      continue;
    SmallVector<const Use *, 4> Incoming;
    for (const Use &U : Phi.incoming_values())
      Incoming.push_back(&U);
    SmallVector<const Use *, 4> Steps;
    SmallVector<BasicBlock *, 4> Resets;
    bool Valid = true;
    Value *Next = nullptr;
    while (Valid && !Incoming.empty()) {
      if (!Work.spend())
        return false;
      const Use &U = *Incoming.pop_back_val();
      auto *Merge = cast<PHINode>(U.getUser());
      auto *Pred = Merge->getIncomingBlock(U);
      if (!L.contains(Pred)) {
        Valid = match(U.get(), m_Zero());
      } else if (match(U.get(), m_Zero())) {
        Resets.push_back(Pred);
      } else if (match(U.get(), m_Add(m_Specific(&Phi), m_One()))) {
        if (Next && Next != U.get())
          Valid = false;
        Next = U.get();
        Steps.push_back(&U);
      } else if (auto *P = dyn_cast<PHINode>(U.get())) {
        // Only a separate latch merges values from this iteration. Header
        // PHIs on a self-edge read each other's previous values in parallel.
        if (Merge != &Phi || Pred == Header || P->getParent() != Pred) {
          Valid = false;
          break;
        }
        for (const Use &Arm : P->incoming_values())
          Incoming.push_back(&Arm);
      } else {
        Valid = false;
      }
    }
    if (!Valid || Steps.empty() || Resets.empty() ||
        !coveredBefore(L, Resets, Work))
      continue;
    for (const User *U : Next->users()) {
      if (!Work.spend())
        return false;
      auto *Cmp = dyn_cast<ICmpInst>(U);
      if (!Cmp || Cmp->getOperand(0) != Next)
        continue;
      auto *Limit = dyn_cast<ConstantInt>(Cmp->getOperand(1));
      if (!Limit || Limit->isZero() ||
          Limit->getValue().ugt(jeandle::getLoopStripMiningIter()))
        continue;
      auto *Br = dyn_cast<BranchInst>(Cmp->getParent()->getTerminator());
      if (!Br || !Br->isConditional() || Br->getCondition() != Cmp)
        continue;
      unsigned Continue;
      switch (Cmp->getPredicate()) {
      case ICmpInst::ICMP_ULT:
      case ICmpInst::ICMP_NE:
        Continue = 0;
        break;
      case ICmpInst::ICMP_UGE:
      case ICmpInst::ICMP_EQ:
        Continue = 1;
        break;
      default:
        continue;
      }
      BasicBlockEdge Edge(Br->getParent(), Br->getSuccessor(Continue));
      if (Edge.isSingleEdge() && llvm::all_of(Steps, [&](const Use *Step) {
            return DT.dominates(Edge, *Step);
          }))
        return true;
    }
  }
  return false;
}

// Reevaluate the clamp on the edge that enters the main unrolled loop.
// InstCombine may test an input of the clamp, or that input plus a constant,
// instead of testing the final batch count.
ConstantRange getCountRangeOnEdge(Value *V, BasicBlock *Pred,
                                  BasicBlock *Header, LazyValueInfo &LVI,
                                  ScalarEvolution &SE, unsigned Depth,
                                  jeandle::SafepointWorkBudget &Work) {
  if (!Work.spend())
    return ConstantRange::getFull(V->getType()->getIntegerBitWidth());
  // A signed distance can include a negative interval and a positive one.
  // Preserve the edge's unsigned lower bound when their exact intersection
  // cannot be represented by one range.
  constexpr auto Prefer = ConstantRange::Unsigned;
  ConstantRange R =
      LVI.getConstantRangeOnEdge(V, Pred, Header)
          .intersectWith(SE.getUnsignedRange(SE.getSCEV(V)), Prefer);
  if (R.isEmptySet() || R.isSingleElement() || !Depth)
    return R;
  auto *Br = dyn_cast<BranchInst>(Pred->getTerminator());
  auto *Test = Br && Br->isConditional()
                   ? dyn_cast<ICmpInst>(Br->getCondition())
                   : nullptr;
  if (Test && Br->getSuccessor(0) != Br->getSuccessor(1) &&
      Test->getOperand(0)->getType() == V->getType()) {
    if (auto *C = dyn_cast<ConstantInt>(Test->getOperand(1))) {
      auto P = Test->getPredicate();
      if (Br->getSuccessor(1) == Header)
        P = ICmpInst::getInversePredicate(P);
      if (auto *Offset = dyn_cast<SCEVConstant>(SE.getMinusSCEV(
              SE.getSCEV(Test->getOperand(0)), SE.getSCEV(V)))) {
        ConstantRange Allowed =
            ConstantRange::makeExactICmpRegion(P, C->getValue());
        R = R.intersectWith(Allowed.sub(ConstantRange(Offset->getAPInt())),
                            Prefer);
      }
    }
  }

  auto Range = [&](Value *Op) {
    return getCountRangeOnEdge(Op, Pred, Header, LVI, SE, Depth - 1, Work);
  };
  if (auto *Cast = dyn_cast<CastInst>(V)) {
    if (isa<TruncInst, ZExtInst, SExtInst>(Cast))
      return R.intersectWith(
          Range(Cast->getOperand(0)).castOp(Cast->getOpcode(), R.getBitWidth()),
          Prefer);
  } else if (auto *Bin = dyn_cast<BinaryOperator>(V)) {
    // A strided batch tests the unclamped distance on the entry edge.
    // Recompute the number of whole steps, including narrowed divisions.
    if (Bin->getOpcode() == Instruction::Sub ||
        Bin->getOpcode() == Instruction::Add ||
        ((Bin->getOpcode() == Instruction::UDiv ||
          Bin->getOpcode() == Instruction::LShr) &&
         isa<ConstantInt>(Bin->getOperand(1))))
      return R.intersectWith(
          Range(Bin->getOperand(0))
              .binaryOp(Bin->getOpcode(), Range(Bin->getOperand(1))),
          Prefer);
  } else if (auto *II = dyn_cast<IntrinsicInst>(V)) {
    switch (II->getIntrinsicID()) {
    case Intrinsic::umin:
    case Intrinsic::umax:
    case Intrinsic::smin:
    case Intrinsic::smax:
      return R.intersectWith(
          ConstantRange::intrinsic(
              II->getIntrinsicID(),
              {Range(II->getArgOperand(0)), Range(II->getArgOperand(1))}),
          Prefer);
    default:
      break;
    }
  }
  return R;
}

bool hasMinimumClampedCount(Value *Count, Type *CompareTy, ConstantInt *Min,
                            BasicBlock *Pred, BasicBlock *Header,
                            LazyValueInfo &LVI, ScalarEvolution &SE,
                            jeandle::SafepointWorkBudget &Work) {
  ConstantRange R = getCountRangeOnEdge(Count, Pred, Header, LVI, SE, 6, Work)
                        .zextOrTrunc(CompareTy->getIntegerBitWidth());
  return !R.isEmptySet() &&
         R.getUnsignedMin().uge(Min->getValue().zextOrTrunc(R.getBitWidth()));
}

// O3 folds a decreasing clamp with a nonnegative endpoint B to
// usub.sat(base, cap + B) + B. Its distance is at most cap, including
// when subtraction saturates. A signed countdown past zero can instead
// use base + ~umin(base, cap - 1).
static bool hasDecreasingBatch(Loop &L, jeandle::SafepointLoopAnalysis &A,
                               uint64_t Budget) {
  auto *Pred = L.getLoopPredecessor();
  auto *Cmp = L.getLatchCmpInst();
  if (!Pred || !Cmp)
    return false;
  auto *Br = cast<BranchInst>(L.getLoopLatch()->getTerminator());
  if (Br->getSuccessor(0) == Br->getSuccessor(1))
    return false;
  auto P = Br->getSuccessor(0) == L.getHeader() ? Cmp->getPredicate()
                                                : Cmp->getInversePredicate();
  Value *Next = Cmp->getOperand(0), *Limit = Cmp->getOperand(1), *Counter;
  const APInt *Step;
  if ((P != ICmpInst::ICMP_SGT && P != ICmpInst::ICMP_UGT) ||
      !L.isLoopInvariant(Limit) ||
      !match(Next, m_Add(m_Value(Counter), m_APInt(Step))) ||
      !Step->isNegative() || Step->isMinSignedValue())
    return false;
  auto *IV = dyn_cast<PHINode>(Counter);
  if (!IV || IV->getParent() != L.getHeader() ||
      IV->getIncomingValueForBlock(L.getLoopLatch()) != Next)
    return false;
  Value *Base = IV->getIncomingValueForBlock(Pred);
  if (!jeandle::hasStableBatchBase(Base, A.Work))
    return false;
  bool Signed = P == ICmpInst::ICMP_SGT || Cmp->hasSameSign();
  if (Signed) {
    if (!cast<BinaryOperator>(Next)->hasNoSignedWrap())
      return false;
  } else if (!Step->isAllOnes() ||
             !A.excludesBatchValue(Base, APInt::getZero(Step->getBitWidth()),
                                   Cmp)) {
    return false;
  }
  unsigned Width = Step->getBitWidth() + 64;
  APInt Allowed = Step->abs().zext(Width) * APInt(Width, Budget);
  const APInt *Cap;
  if (Signed &&
      match(Limit, m_c_NSWAdd(m_Specific(Base),
                              m_Not(m_c_UMin(m_Specific(Base), m_APInt(Cap))))))
    return Cap->zext(Width).ult(Allowed);

  const APInt *Bias;
  Value *Sat;
  bool Offset = match(Limit, m_Add(m_Value(Sat), m_APInt(Bias)));
  if (!match(Offset ? Sat : Limit, m_Intrinsic<Intrinsic::usub_sat>(
                                       m_Specific(Base), m_APInt(Cap))) ||
      Cap->isNegative() || (Offset && Bias->ugt(*Cap)))
    return false;
  return (Offset ? *Cap - *Bias : *Cap).zext(Width).ule(Allowed);
}

// A trunc nuw excludes negative values of its source on defined executions.
// SCEV sometimes only retains the signed upper bound of a clamped distance.
static APInt getChunkUpperBound(Value *Chunk, ScalarEvolution &SE) {
  Value *V = Chunk;
  bool AtLeastOne = match(Chunk, m_c_UMax(m_Value(V), m_One()));
  auto Max = SE.getUnsignedRangeMax(SE.getSCEV(Chunk));
  if (auto *T = dyn_cast<TruncInst>(AtLeastOne ? V : Chunk);
      T && T->hasNoUnsignedWrap()) {
    auto Wide = SE.getSignedRangeMax(SE.getSCEV(T->getOperand(0)));
    if (Wide.isIntN(Max.getBitWidth()))
      Max = APIntOps::umin(Max, Wide.trunc(Max.getBitWidth()));
  }
  return AtLeastOne && Max.isZero() ? Max + 1 : Max;
}

// Index widening may leave the prologue's exit merge in i32. Its two
// inputs must be the original batch base and a lossless advance from that
// same base. A truncation that can drop high bits would restart the batch.
static Value *getNarrowPrefixBase(Loop &L, Value *Start,
                                  jeandle::SafepointLoopAnalysis &A) {
  auto *Merge = dyn_cast<PHINode>(Start);
  if (!Merge || !Merge->getType()->isIntegerTy(32) ||
      Merge->getNumIncomingValues() != 2)
    return nullptr;
  for (unsigned I : {0u, 1u}) {
    auto *Trunc = dyn_cast<TruncInst>(Merge->getIncomingValue(I));
    if (!Trunc || !Trunc->hasNoUnsignedWrap())
      continue;
    Value *Base = Merge->getIncomingValue(1 - I);
    Value *Next = Trunc->getOperand(0);
    Value *Counter;
    if (!match(Next, m_NUWAdd(m_Value(Counter), m_One())))
      continue;
    auto *IV = dyn_cast<PHINode>(Counter);
    if (!IV)
      continue;
    Loop *Prefix = A.LI.getLoopFor(IV->getParent());
    if (!Prefix || Prefix == &L ||
        Prefix->getParentLoop() != L.getParentLoop() ||
        IV->getParent() != Prefix->getHeader() ||
        !Prefix->isLoopInvariant(Base) ||
        !A.Work.spend(IV->getNumIncomingValues()))
      continue;
    BasicBlock *Latch = Prefix->getLoopLatch();
    BasicBlock *Entry = Prefix->getLoopPredecessor();
    if (!Latch || !Entry || IV->getIncomingValueForBlock(Latch) != Next ||
        !match(IV->getIncomingValueForBlock(Entry), m_ZExt(m_Specific(Base))))
      continue;
    if (jeandle::hasStableBatchBase(Base, A.Work))
      return Base;
  }
  return nullptr;
}

// A range assumption on every header visit keeps the widened IV in the
// nonnegative signed int domain, including iterations with a side exit.
static bool hasIntIndexRange(PHINode &IV, jeandle::SafepointLoopAnalysis &A) {
  if (!A.Work.spend(IV.getParent()->size()))
    return false;
  for (Instruction &I : *IV.getParent()) {
    auto *AI = dyn_cast<AssumeInst>(&I);
    Value *Length;
    if (AI &&
        match(AI->getArgOperand(0),
              m_SpecificICmp(ICmpInst::ICMP_ULT, m_Specific(&IV),
                             m_Value(Length))) &&
        A.SE.getUnsignedRangeMax(A.SE.getSCEV(Length)).ule(INT32_MAX))
      return true;
  }
  return false;
}

// O3 widens the array index but can leave the batch limit and the latch
// test in i32. A unit step cannot cross INT_MAX on the first update or
// after a successful signed less-than test.
bool hasWidenedBatch(Loop &L, jeandle::SafepointLoopAnalysis &A,
                     uint64_t Budget) {
  BasicBlock *Pred = L.getLoopPredecessor();
  ICmpInst *Cmp = L.getLatchCmpInst();
  if (!Pred || !Cmp)
    return false;
  auto *Br = cast<BranchInst>(L.getLoopLatch()->getTerminator());
  if (Br->getSuccessor(0) == Br->getSuccessor(1))
    return false;
  auto P = Br->getSuccessor(0) == L.getHeader() ? Cmp->getPredicate()
                                                : Cmp->getInversePredicate();
  Value *Index = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
  if (P == ICmpInst::ICMP_NE) {
    // A widened unit recurrence visits the same low bits as its original
    // IV. Prove the clamp in the comparison width before the truncation.
    if (!L.isLoopInvariant(Limit))
      std::swap(Index, Limit);
    Value *Next, *IV, *Base;
    if (!L.isLoopInvariant(Limit) || !Index->getType()->isIntegerTy(32) ||
        !match(Index, m_Trunc(m_Value(Next))) ||
        !match(Next, m_Add(m_Value(IV), m_One())))
      return false;
    auto *Phi = dyn_cast<PHINode>(IV);
    return Phi && Phi->getParent() == L.getHeader() &&
           Phi->getIncomingValueForBlock(L.getLoopLatch()) == Next &&
           match(Phi->getIncomingValueForBlock(Pred), m_ZExt(m_Value(Base))) &&
           Base->getType() == Limit->getType() &&
           A.hasBoundedPostTestedLimit(Base, Limit, Cmp, Budget);
  }
  if (P == ICmpInst::ICMP_SGT)
    std::swap(Index, Limit);
  else if (P != ICmpInst::ICMP_SLT && P != ICmpInst::ICMP_ULT)
    return false;
  Value *Next, *Counter, *Base, *Chunk, *Sum;
  bool Widened = match(Limit, m_ZExt(m_Value(Sum)));
  if (Widened)
    Next = Index;
  else if (P == ICmpInst::ICMP_ULT || !Index->getType()->isIntegerTy(32) ||
           !match(Index, m_Trunc(m_Value(Next))))
    return false;
  const APInt *Step;
  if (!match(Next, m_Add(m_Value(Counter), m_APInt(Step))) ||
      !Step->isStrictlyPositive() || !Step->isSignedIntN(32))
    return false;
  auto *IV = dyn_cast<PHINode>(Counter);
  if (!IV || IV->getParent() != L.getHeader() ||
      IV->getIncomingValueForBlock(L.getLoopLatch()) != Next ||
      !L.isLoopInvariant(Limit))
    return false;
  Value *Start = IV->getIncomingValueForBlock(Pred);
  auto *Merge = dyn_cast<PHINode>(Start);
  auto *Init = dyn_cast<ZExtInst>(Start);
  if (Init && cast<BinaryOperator>(Next)->hasNoUnsignedWrap()) {
    if (Value *Base = getNarrowPrefixBase(L, Init->getOperand(0), A)) {
      if (Widened && P == ICmpInst::ICMP_ULT &&
          match(Sum, m_c_UMin(m_Intrinsic<Intrinsic::uadd_sat>(m_Specific(Base),
                                                               m_Value(Chunk)),
                              m_Value())))
        return getChunkUpperBound(Chunk, A.SE).ule(Budget);
      // A continuing latch passes its next IV to the header, where the
      // range check proves the truncation exact. Wrapping the upper
      // endpoint can only shorten the remaining signed distance.
      if (!Widened && match(Limit, m_c_Add(m_Specific(Base), m_Value(Chunk))) &&
          getChunkUpperBound(Chunk, A.SE).ule(Budget) &&
          hasIntIndexRange(*IV, A))
        return true;
    }
  }
  bool Prefix = false;
  if (Merge) {
    // A peeled prefix can only shorten the remaining signed distance.
    if (Widened || !cast<BinaryOperator>(Next)->hasNoSignedWrap() ||
        !(Base = A.getWidenedBatchBase(*Merge)))
      return false;
    if (!cast<TruncInst>(Index)->hasNoSignedWrap()) {
      // The main loop can keep only trunc nuw after runtime unrolling.
      // Recover the actual extension supplying the prologue bypass.
      if (!A.Work.spend(Merge->getNumIncomingValues()))
        return false;
      for (Value *V : Merge->incoming_values())
        if (match(V, m_ZExt(m_Specific(Base)))) {
          Init = cast<ZExtInst>(V);
          break;
        }
      Prefix = true;
    }
  } else if (!match(Start, m_ZExt(m_Value(Base)))) {
    // A fully peeled prefix leaves a constant advance instead of a PHI.
    Value *Wide;
    const APInt *Advance;
    if (Widened || !match(Start, m_NUWAdd(m_Value(Wide), m_APInt(Advance))) ||
        !Advance->isStrictlyPositive() || Advance->ugt(Budget) ||
        !match(Wide, m_ZExt(m_Value(Base))))
      return false;
    Init = cast<ZExtInst>(Wide);
    Prefix = true;
  }
  if (!Base->getType()->isIntegerTy(32) ||
      !match(Widened ? Sum : Limit,
             m_c_NSWAdd(m_Specific(Base), m_Value(Chunk))) ||
      !jeandle::hasStableBatchBase(Base, A.Work))
    return false;
  APInt Allowed = Step->zext(Step->getBitWidth() + 64) *
                  APInt(Step->getBitWidth() + 64, Budget);
  APInt Upper = getChunkUpperBound(Chunk, A.SE);
  if (Upper.zext(Allowed.getBitWidth()).ugt(Allowed))
    return false;
  if (Prefix &&
      (Upper.ugt(Budget) || !cast<BinaryOperator>(Limit)->hasNoUnsignedWrap()))
    return false;
  if (Merge && !Prefix)
    return true;
  if (Widened)
    return cast<BinaryOperator>(Next)->hasNoUnsignedWrap() &&
           cast<BinaryOperator>(Sum)->hasNoUnsignedWrap();
  if (Prefix || !Step->isOne()) {
    auto Last = APInt::getSignedMaxValue(32) - Step->trunc(32);
    if (!Prefix && A.SE.getSignedRangeMax(A.SE.getSCEV(Base)).sle(Last) &&
        A.SE.getSignedRangeMax(A.SE.getSCEV(Limit)).sle(Last + 1))
      return true;
    // A single-exit widened loop with a nonnegative start and limit cannot
    // cross INT_MAX on a defined execution. All subsequent truncations
    // would be negative until trunc nuw produced poison at the latch.
    if (!Init || !Init->hasNonNeg() ||
        !cast<TruncInst>(Index)->hasNoUnsignedWrap() ||
        !cast<BinaryOperator>(Next)->hasNoUnsignedWrap() ||
        Upper.ugt(INT32_MAX) || !L.isInnermost() ||
        L.getExitingBlock() != L.getLoopLatch())
      return false;
    for (BasicBlock *BB : L.blocks()) {
      if (!A.Work.spend(BB->size()) || llvm::any_of(*BB, [](Instruction &I) {
            // A plain llvm.assume from a removed range check cannot
            // unwind or transfer control away from this latch.
            auto *Call = dyn_cast<CallBase>(&I);
            return Call &&
                   (!isa<AssumeInst>(Call) || Call->hasOperandBundles());
          }))
        return false;
    }
    return true;
  }
  if (A.excludesBatchValue(Base, APInt::getSignedMaxValue(32), Cmp))
    return true;
  // With a smaller endpoint the clamp cannot be zero at INT_MAX.
  // Adding a positive chunk to INT_MAX would violate nsw.
  Value *End;
  const APInt *Cap;
  return match(Chunk,
               m_UMin(m_Sub(m_Value(End), m_Specific(Base)), m_APInt(Cap))) &&
         !Cap->isZero() &&
         !A.SE.getSignedRangeMax(A.SE.getSCEV(End)).isMaxSignedValue();
}

bool isPostTestedCount(Value *Count, jeandle::SafepointLoopAnalysis &A,
                       uint64_t Budget) {
  Value *End, *Base;
  auto *I = dyn_cast<Instruction>(Count);
  return I && match(I, m_Sub(m_Value(End), m_Value(Base))) &&
         A.hasBoundedPostTestedLimit(Base, End, I, Budget);
}

// An unsigned post-tested batch ends at max(min(base +sat cap, limit),
// base + 1). On defined executions its count is in [1, cap] for cap >= 1.
// O3 folds the short-batch test into base - end >u -step.
static bool isUnsignedBatchGuard(ICmpInst &Test, BranchInst &Guard, Loop &L,
                                 Value *End, ConstantInt *Step, Value *&Base,
                                 jeandle::SafepointLoopAnalysis &A,
                                 uint64_t Budget) {
  auto &SE = A.SE;
  auto &Work = A.Work;
  if (Guard.getSuccessor(0) == Guard.getSuccessor(1))
    return false;
  auto P = Guard.getSuccessor(0) == L.getHeader() ? Test.getPredicate()
                                                  : Test.getInversePredicate();
  const APInt *Threshold;
  if (P != ICmpInst::ICMP_ULE ||
      !match(Test.getOperand(1), m_APInt(Threshold)) ||
      !APInt::isSameValue(*Threshold, -Step->getValue()) ||
      !match(Test.getOperand(0), m_Sub(m_Value(Base), m_Specific(End))) ||
      !jeandle::hasStableBatchBase(End, Work))
    return false;
  if (A.hasBoundedPostTestedLimit(Base, End, &Test, Budget))
    return true;

  // An unsigned saturated post-test is strictly ahead of its base in
  // the source width. Zero extension therefore preserves the entire
  // positive distance, including when the saturated addition hit UINT_MAX.
  Value *NarrowBase, *NarrowEnd;
  if (match(Base, m_ZExt(m_Value(NarrowBase))) &&
      match(End, m_ZExt(m_Value(NarrowEnd))) &&
      NarrowBase->getType() == NarrowEnd->getType() &&
      match(NarrowEnd, m_UMax(m_Value(), m_Value())) &&
      A.hasBoundedPostTestedLimit(NarrowBase, NarrowEnd, &Test, Budget))
    return true;

  // Widening both ends of a signed batch preserves its distance only
  // inside the nonnegative domain. The outer PHI starts nonnegative.
  // Taking max with base + 1 preserves this invariant on every backedge
  // once INT_MAX is excluded. The clamped difference reconstructs the
  // original signed endpoint exactly or advances by at most the cap.
  Value *Start, *Last, *Distance, *Limit;
  const APInt *Bound;
  if (!match(Base, m_ZExt(m_Value(Start))) ||
      !match(End, m_ZExt(m_Value(Last))) ||
      !Start->getType()->isIntegerTy(32) ||
      !match(Last, m_c_SMax(m_c_Add(m_Specific(Start), m_Value(Distance)),
                            m_Add(m_Specific(Start), m_One()))) ||
      !match(Distance,
             m_Trunc(m_SMin(m_Sub(m_Value(Limit), m_SExt(m_Specific(Start))),
                            m_APInt(Bound)))) ||
      Bound->isNegative() || Bound->ugt(Budget) ||
      SE.getSignedRange(SE.getSCEV(Limit)).getMinSignedBits() > 32 ||
      !A.excludesBatchValue(Start, APInt::getSignedMaxValue(32), &Test))
    return false;
  auto *Phi = dyn_cast<PHINode>(Start);
  return Phi && Work.spend(Phi->getNumIncomingValues()) &&
         llvm::all_of(Phi->incoming_values(), [&](Value *V) {
           return V == Last || SE.isKnownNonNegative(SE.getSCEV(V));
         });
}

// A runtime-unrolled loop can start after a separate remainder loop. Recover
// its start on both incoming edges: Base when the remainder is zero and
// Base + (Chunk % Step) on exit from the prologue. The main loop then reaches
// Base + Chunk after exactly floor(Chunk / Step) iterations.
bool isBoundedUnrolledLoop(Loop &L, jeandle::SafepointLoopAnalysis &Analysis,
                           LazyValueInfo &LVI, uint64_t Budget) {
  auto &SE = Analysis.SE;
  auto &Work = Analysis.Work;
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Pred = L.getLoopPredecessor();
  if (!Budget || !Latch || !Pred)
    return false;
  auto *Br = dyn_cast<BranchInst>(Latch->getTerminator());
  if (!Br || !Br->isConditional())
    return false;
  auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
  if (!Cmp || !Cmp->getOperand(0)->getType()->isIntegerTy() ||
      Br->getSuccessor(0) == Br->getSuccessor(1))
    return false;
  // Strict relational continuations also stop at equality. The same
  // exact-remainder proof applies even if they exit a group earlier.
  auto P = Br->getSuccessor(0) == L.getHeader() ? Cmp->getPredicate()
                                                : Cmp->getInversePredicate();
  if (P != ICmpInst::ICMP_NE && P != ICmpInst::ICMP_ULT)
    return false;
  for (PHINode &IV : L.getHeader()->phis()) {
    if (!Work.spend())
      return false;
    if (!IV.getType()->isIntegerTy())
      continue;
    auto *Start = dyn_cast<PHINode>(IV.getIncomingValueForBlock(Pred));
    if (!Start || Start->getNumIncomingValues() != 2 ||
        Start->getParent() != Pred)
      continue;
    Value *Next = IV.getIncomingValueForBlock(Latch);
    ConstantInt *Step = nullptr;
    if (!match(Next, m_Add(m_Specific(&IV), m_ConstantInt(Step))) ||
        !Step->getValue().isPowerOf2() || Step->isOne())
      continue;
    Value *Checked = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
    if (!L.isLoopInvariant(Limit))
      std::swap(Checked, Limit);
    if (!L.isLoopInvariant(Limit) ||
        !Step->getValue().isIntN(Limit->getType()->getIntegerBitWidth()))
      continue;
    if (auto *Trunc = dyn_cast<TruncInst>(Checked))
      Checked = Trunc->getOperand(0);
    // An inclusive source loop can compare its last unrolled lane rather
    // than the next header IV. In that case Base + Count is the last IV and
    // the number of source iterations is Count + 1.
    bool LastLane = Checked != Next;
    if (LastLane) {
      auto LastStep = jeandle::getConstantAddStep(Checked, &IV);
      if (!LastStep || *LastStep != Step->getValue() - 1)
        continue;
    }

    // The peeled start and exit must use the same base and count, even
    // when the count is derived from a different offset. Widening the sum
    // distributes over its operands only if it cannot wrap.
    auto *Ext = dyn_cast<ZExtInst>(Limit);
    auto *Sum = dyn_cast<BinaryOperator>(Ext ? Ext->getOperand(0) : Limit);
    Value *Delta = nullptr, *BatchBase = nullptr;
    bool ReverseDelta = false;
    bool WideDelta =
        Ext && Sum && Sum->getOpcode() == Instruction::Add &&
        !Sum->hasNoUnsignedWrap() &&
        SE.getUnsignedRangeMax(SE.getSCEV(Sum->getOperand(0)))
            .ugt(~SE.getUnsignedRangeMax(SE.getSCEV(Sum->getOperand(1))));
    if (!LastLane &&
        (WideDelta || isa<IntrinsicInst>(Ext ? Ext->getOperand(0) : Limit))) {
      auto *Guard = dyn_cast<BranchInst>(Pred->getTerminator());
      auto *Test = Guard && Guard->isConditional()
                       ? dyn_cast<ICmpInst>(Guard->getCondition())
                       : nullptr;
      if (!Test)
        continue;
      if (isUnsignedBatchGuard(*Test, *Guard, L, Limit, Step, BatchBase,
                               Analysis, Budget)) {
        ReverseDelta = true;
        Delta = Test->getOperand(0);
      } else if (!match(Test->getOperand(0),
                        m_Add(m_Value(Delta), m_AllOnes())) ||
                 !match(Delta, m_Sub(m_Specific(Limit), m_Value(BatchBase))) ||
                 !isPostTestedCount(Delta, Analysis, Budget)) {
        continue;
      }
    } else if (WideDelta || !Sum || Sum->getOpcode() != Instruction::Add ||
               !jeandle::hasStableBatchBase(Sum, Work)) {
      continue;
    }
    auto InCompareType = [&](Value *V) {
      return SE.getTruncateOrZeroExtend(SE.getSCEV(V), Limit->getType());
    };
    for (unsigned I = 0; I < (Delta ? 1u : 2u); ++I) {
      const SCEV *Base = InCompareType(Delta ? BatchBase : Sum->getOperand(I));
      Value *Count = Delta ? Delta : Sum->getOperand(1 - I);
      const SCEV *Chunk = InCompareType(Count);
      if (ReverseDelta)
        Chunk = SE.getNegativeSCEV(Chunk);
      // Match the prologue's widened umax even if O3 narrowed the final
      // chunk calculation before adding it to the outer IV.
      Value *A, *B;
      if (match(Count, m_Intrinsic<Intrinsic::umax>(m_Value(A), m_Value(B))))
        Chunk = SE.getUMaxExpr(InCompareType(A), InCompareType(B));
      uint64_t MaxCount = Budget - LastLane;
      APInt Upper = SE.getUnsignedRangeMax(Chunk);
      bool WithinBudget = Delta || Upper.ule(MaxCount);
      // trunc nuw has a nonnegative source on every defined execution. An
      // upper signed bound on that source also bounds the unsigned result.
      if (!WithinBudget &&
          match(Count, m_Intrinsic<Intrinsic::umax>(m_Value(A), m_One()))) {
        if (auto *Trunc = dyn_cast<TruncInst>(A);
            Trunc && Trunc->hasNoUnsignedWrap())
          WithinBudget = SE.getSignedRangeMax(SE.getSCEV(Trunc->getOperand(0)))
                             .ule(MaxCount);
      }
      // Adding one for the inclusive endpoint must fit the comparison type.
      if (LastLane && Upper.isMaxValue() && Upper.ule(MaxCount))
        continue;
      if (!WithinBudget)
        continue;
      const SCEV *S = InCompareType(Step);
      const SCEV *TripCount =
          LastLane ? SE.getAddExpr(Chunk, SE.getOne(Chunk->getType())) : Chunk;
      // Compute the remainder in the original type when the guard masks
      // the unextended count. SCEV may distribute the extension over umin.
      const SCEV *WideRem = SE.getURemExpr(TripCount, S);
      const SCEV *Rem = WideRem;
      if (Ext && !Delta && !LastLane &&
          Step->getValue().isIntN(Count->getType()->getIntegerBitWidth()))
        Rem = SE.getZeroExtendExpr(
            SE.getURemExpr(SE.getSCEV(Count),
                           SE.getTruncateExpr(S, Count->getType())),
            Limit->getType());
      auto *MinCount =
          ConstantInt::get(Step->getContext(), Step->getValue() - LastLane);
      if (!ReverseDelta &&
          !SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_UGE, Chunk,
                                       InCompareType(MinCount)) &&
          !hasMinimumClampedCount(Count, Limit->getType(), MinCount, Pred,
                                  L.getHeader(), LVI, SE, Work)) {
        auto *EntryBr = dyn_cast<BranchInst>(Pred->getTerminator());
        auto *Test = EntryBr && EntryBr->isConditional()
                         ? dyn_cast<ICmpInst>(EntryBr->getCondition())
                         : nullptr;
        if (!Test || EntryBr->getSuccessor(0) == EntryBr->getSuccessor(1))
          continue;
        auto P = Test->getPredicate();
        if (EntryBr->getSuccessor(1) == L.getHeader())
          P = CmpInst::getInversePredicate(P);
        auto *Min = dyn_cast<ConstantInt>(Test->getOperand(1));
        Value *Tested = Test->getOperand(0);
        if (P != ICmpInst::ICMP_UGE || !Min)
          continue;
        // An unsigned (Count - 1) >= (Step - 1) comparison also accepts
        // zero. Rule it out on the incoming outer-loop edges first.
        Value *OffsetBase;
        const APInt *EndValue, *CapValue;
        if (match(Tested, m_Add(m_Specific(Count), m_AllOnes())) &&
            APInt::isSameValue(Min->getValue(), MinCount->getValue() - 1) &&
            (Delta ||
             (match(Count, m_UMin(m_Sub(m_APInt(EndValue), m_Value(OffsetBase)),
                                  m_APInt(CapValue))) &&
              !CapValue->isZero() &&
              Analysis.excludesBatchValue(OffsetBase, *EndValue, Test))))
          Tested = Count;
        else if (!APInt::isSameValue(Min->getValue(), MinCount->getValue()))
          continue;
        // A wider entry guard must constrain the same numeric count seen by
        // the narrower exit test. A trunc nuw can establish this even when
        // SCEV does not propagate its source range.
        bool Fits = Tested->getType()->getIntegerBitWidth() <=
                        Limit->getType()->getIntegerBitWidth() ||
                    SE.getUnsignedRangeMax(SE.getSCEV(Tested))
                        .isIntN(Limit->getType()->getIntegerBitWidth());
        if (!Fits &&
            match(Count, m_Intrinsic<Intrinsic::umax>(m_Value(A), m_One())))
          if (auto *T = dyn_cast<TruncInst>(A))
            Fits = T->hasNoUnsignedWrap() && T->getOperand(0) == Tested;
        if (!Fits || !SE.isKnownPredicate(ICmpInst::ICMP_ULE,
                                          InCompareType(Tested), Chunk))
          continue;
      }
      // If even the maximum count is smaller than one unrolled group,
      // the proven entry guard makes the main loop unreachable.
      if (Step->getValue().ugt(Budget) && !LastLane)
        return true;
      if (llvm::all_of(Start->incoming_values(), [&](const Use &Incoming) {
            const SCEV *V = SE.getSCEV(Incoming.get());
            BasicBlock *BB = Start->getIncomingBlock(Incoming);
            Loop *Prologue = Analysis.LI.getLoopFor(BB);
            if (Prologue && Prologue->getParentLoop() == L.getParentLoop() &&
                Prologue->isLoopExiting(BB)) {
              // A failed bounds or null check can exit the prologue early.
              // Only the normal exit supplies this incoming value.
              if (auto *AR = dyn_cast<SCEVAddRecExpr>(V);
                  AR && AR->getLoop() == Prologue && AR->isAffine() &&
                  Prologue->getLoopLatch() == BB) {
                auto *EC = SE.getExitCount(Prologue, BB);
                if (!isa<SCEVCouldNotCompute>(EC))
                  V = AR->evaluateAtIteration(EC, SE);
              } else if (Prologue->getExitingBlock() == BB &&
                         Prologue->getUniqueExitBlock() == Start->getParent()) {
                V = SE.getSCEVAtScope(V, L.getParentLoop());
              }
            }
            V = SE.getTruncateOrZeroExtend(V, Limit->getType());
            // The prologue may form umax before or after widening. Both
            // forms agree on the low bits used by the power-of-two step.
            if (V == SE.getAddExpr(Base, Rem) ||
                V == SE.getAddExpr(Base, WideRem))
              return true;
            // For a singly peeled prologue the adjustment can be a
            // constant. Query the actual remainder on this PHI edge.
            for (BasicBlock *Arm : Start->blocks()) {
              auto *Br = dyn_cast<BranchInst>(Arm->getTerminator());
              auto *Test = Br && Br->isConditional()
                               ? dyn_cast<ICmpInst>(Br->getCondition())
                               : nullptr;
              if (!Test || !Test->isEquality() ||
                  !isa<ConstantInt>(Test->getOperand(1)) ||
                  !Analysis.DT.dominates(Test->getOperand(0),
                                         BB->getTerminator()))
                continue;
              Value *Tested = Test->getOperand(0);
              if (!Tested->getType()->isIntegerTy() ||
                  !SE.isSCEVable(Tested->getType()))
                continue;
              auto *C = dyn_cast_or_null<ConstantInt>(
                  LVI.getConstantOnEdge(Tested, BB, Start->getParent()));
              if (!C)
                continue;
              // Equality on low bits also proves the inclusive remainder:
              // (Count & (Step-1)) == Step-1 implies (Count+1) % Step == 0.
              unsigned LowBits = Step->getValue().logBase2();
              Type *LowTy = IntegerType::get(IV.getContext(), LowBits);
              auto *Diff = dyn_cast<SCEVConstant>(SE.getMinusSCEV(
                  SE.getTruncateOrZeroExtend(Rem, LowTy),
                  SE.getTruncateOrZeroExtend(SE.getSCEV(Tested), LowTy)));
              if (!Diff && Rem != WideRem)
                Diff = dyn_cast<SCEVConstant>(SE.getMinusSCEV(
                    SE.getTruncateOrZeroExtend(WideRem, LowTy),
                    SE.getTruncateOrZeroExtend(SE.getSCEV(Tested), LowTy)));
              if (!Diff)
                continue;
              APInt EdgeRem =
                  C->getValue().zextOrTrunc(LowBits) + Diff->getAPInt();
              const SCEV *Adjustment = SE.getConstant(
                  EdgeRem.zext(Limit->getType()->getIntegerBitWidth()));
              if (V == SE.getAddExpr(Base, Adjustment))
                return true;
            }
            return false;
          }))
        return true;
    }
  }
  return false;
}

// Unrolling from zero counts to (visits & -step). InstCombine may clear
// additional high bits known to be zero. Check that all significant bits
// survive the mask, and re-evaluate visits on the edge into the main loop.
static bool hasAlignedMainCount(Value *Count, const APInt &Mask,
                                const APInt &Step, BasicBlock *Pred, Loop &L,
                                jeandle::SafepointLoopAnalysis &A,
                                LazyValueInfo &LVI, uint64_t Budget) {
  if (!Step.isPowerOf2() || Step.isOne() || !(Mask & (Step - 1)).isZero() ||
      Step.ugt(Budget) || !jeandle::hasStableBatchBase(Count, A.Work))
    return false;
  BasicBlock *Guard = Pred->getSinglePredecessor();
  if (!Guard)
    return false;
  auto Range = getCountRangeOnEdge(Count, Guard, Pred, LVI, A.SE, 6, A.Work);
  if (Range.isEmptySet())
    return false;
  APInt Max = Range.getUnsignedMax();
  if (Max.ule(Budget) &&
      Max.getActiveBits() <= (Mask | (Step - 1)).countr_one()) {
    if (Range.getUnsignedMin().uge(Step))
      return true;
    // The pairwise countdown may test base > limit before forming
    // 1 + umin(base - smin(base, limit), cap).
    Value *Base, *End;
    const APInt *Cap;
    if (Step == 2 &&
        match(Count,
              m_Add(m_UMin(m_Sub(m_Value(Base),
                                 m_c_SMin(m_Deferred(Base), m_Value(End))),
                           m_APInt(Cap)),
                    m_One())) &&
        !Cap->isZero() && !Cap->isMaxValue() &&
        A.SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_SGT,
                                      A.SE.getSCEV(Base), A.SE.getSCEV(End)))
      return true;
  }
  // A widened inclusive distance may lose its unsigned lower bound
  // in SCEV. The subtrahend is at most the original nonnegative base.
  Value *Wide, *Base, *Low;
  if (!match(Count,
             m_Sub(m_Add(m_Value(Wide), m_One()), m_ZExt(m_Value(Low)))) ||
      !match(Wide, m_ZExt(m_Value(Base))) ||
      !cast<ZExtInst>(Wide)->hasNonNeg() || !Base->getType()->isIntegerTy(32) ||
      !match(Low, m_c_UMin(m_Specific(Base), m_Value())) || Mask != -Step ||
      Budget < UINT32_MAX)
    return false;
  const SCEV *Distance =
      A.SE.getMinusSCEV(A.SE.getSCEV(Count), A.SE.getOne(Count->getType()));
  return A.SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_UGE, Distance,
                                       A.SE.getConstant(Step - 1));
}

// A post-tested remainder loop is short only when its target is nonzero.
// On an inclusive batch LLVM often tests (count & mask) != mask on entry,
// then counts to ((count + 1) & mask).
bool hasBoundedMaskedCount(Loop &L, jeandle::SafepointLoopAnalysis &A,
                           LazyValueInfo &LVI, uint64_t Budget) {
  auto &SE = A.SE;
  BasicBlock *Pred = L.getLoopPredecessor();
  BasicBlock *Latch = L.getLoopLatch();
  ICmpInst *Cmp = L.getLatchCmpInst();
  if (!Pred || !Cmp || !Cmp->isEquality())
    return false;
  auto *Br = cast<BranchInst>(Latch->getTerminator());
  if (Br->getSuccessor(0) == Br->getSuccessor(1) ||
      Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_EQ) !=
          L.getHeader())
    return false;

  Value *Next = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
  if (!L.isLoopInvariant(Limit))
    std::swap(Next, Limit);
  Value *Counter;
  const APInt *Mask, *Step;
  Value *Count;
  if (!L.isLoopInvariant(Limit) ||
      !match(Limit, m_c_And(m_Value(Count), m_APInt(Mask))) ||
      !match(Next, m_Add(m_Value(Counter), m_APInt(Step))))
    return false;
  auto *Phi = dyn_cast<PHINode>(Counter);
  if (!Phi || Phi->getParent() != L.getHeader() ||
      Phi->getIncomingValueForBlock(Latch) != Next ||
      !match(Phi->getIncomingValueForBlock(Pred), m_Zero()))
    return false;
  if (!Step->isOne())
    return hasAlignedMainCount(Count, *Mask, *Step, Pred, L, A, LVI, Budget);
  if (!Mask->isMask() ||
      (Mask->ugt(Budget) && !isPostTestedCount(Count, A, Budget)))
    return false;

  // An epilogue preheader may carry an assume instead of a conditional
  // edge. A finite SCEV bound on this exact remainder recurrence also
  // proves that it cannot take the wraparound path through zero.
  if (jeandle::backedgeCountProvablyLessThan(L, Budget, SE))
    return true;
  auto *Guard = dyn_cast<BranchInst>(Pred->getTerminator());
  auto *Test = Guard && Guard->isConditional()
                   ? dyn_cast<ICmpInst>(Guard->getCondition())
                   : nullptr;
  if (!Test || !Test->isEquality() ||
      Guard->getSuccessor(0) == Guard->getSuccessor(1) ||
      Guard->getSuccessor(Test->getPredicate() == ICmpInst::ICMP_EQ) !=
          L.getHeader())
    return false;
  auto *C = dyn_cast<ConstantInt>(Test->getOperand(1));
  Value *Tested = Test->getOperand(0);
  if (!C || C->getType() != Limit->getType() ||
      SE.getUnsignedRangeMax(SE.getSCEV(Tested)).ugt(*Mask))
    return false;
  // Both quantities are at most Mask. Knowing their difference modulo
  // Mask+1 identifies the one tested value for which the target is zero.
  Type *Low = IntegerType::get(Cmp->getContext(), Mask->popcount());
  const SCEV *Diff =
      SE.getMinusSCEV(SE.getTruncateOrZeroExtend(SE.getSCEV(Limit), Low),
                      SE.getTruncateOrZeroExtend(SE.getSCEV(Tested), Low));
  auto *D = dyn_cast<SCEVConstant>(Diff);
  return D && C->getValue() == (-D->getAPInt()).zextOrTrunc(C->getBitWidth());
}

// After a countdown prologue the first main IV is
// n - ((n + 1) % stride). With n >= stride - 1 this is nonnegative and
// congruent to stride - 1, so the last lane reaches zero exactly.
static bool hasAlignedCountdown(Loop &L, PHINode &IV, const APInt &LastStep,
                                Value *Limit, jeandle::SafepointLoopAnalysis &A,
                                LazyValueInfo &LVI) {
  auto *Pred = L.getLoopPredecessor();
  auto *Start = dyn_cast<PHINode>(IV.getIncomingValueForBlock(Pred));
  auto Update = jeandle::getConstantAddStep(
      IV.getIncomingValueForBlock(L.getLoopLatch()), &IV);
  if ((!IV.getType()->isIntegerTy(32) && !IV.getType()->isIntegerTy(64)) ||
      !match(Limit, m_Zero()) || !Update || !Update->isNegative() ||
      !(-*Update).isPowerOf2() || LastStep != *Update + 1 || !Start ||
      Start->getParent() != Pred || Start->getNumIncomingValues() != 2)
    return false;

  APInt Mask = -LastStep;
  auto &SE = A.SE;
  for (unsigned I : {0u, 1u}) {
    BasicBlock *Bypass = Start->getIncomingBlock(I);
    BasicBlock *Latch = Start->getIncomingBlock(1 - I);
    auto *Prologue = A.LI.getLoopFor(Latch);
    if (!Prologue || Prologue == &L ||
        Prologue->getParentLoop() != L.getParentLoop() ||
        Prologue->getLoopPredecessor() != Bypass ||
        Prologue->getLoopLatch() != Latch ||
        Prologue->getExitingBlock() != Latch)
      continue;
    Value *Base = Start->getIncomingValue(I);
    auto *Br = dyn_cast<BranchInst>(Bypass->getTerminator());
    auto *Test = Br && Br->isConditional()
                     ? dyn_cast<ICmpInst>(Br->getCondition())
                     : nullptr;
    if (!Test || !Test->isEquality() ||
        Br->getSuccessor(Test->getPredicate() == ICmpInst::ICMP_NE) != Pred ||
        !match(Test->getOperand(0),
               m_c_And(m_Specific(Base), m_SpecificInt(Mask))) ||
        !match(Test->getOperand(1), m_SpecificInt(Mask)) ||
        !jeandle::hasStableBatchBase(Base, A.Work))
      continue;
    Value *Source = Base;
    if (Base->getType()->isIntegerTy(64) &&
        (!match(Base, m_ZExt(m_Value(Source))) ||
         !Source->getType()->isIntegerTy(32) || !Mask.isIntN(32)))
      continue;
    const SCEV *N = SE.getSCEV(Base);
    if (!SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_UGE, SE.getSCEV(Source),
                                     SE.getConstant(Mask.zextOrTrunc(32))) ||
        LVI.getConstantRange(Source, Br, false).getSignedMin().isNegative())
      continue;
    const SCEV *Rem = SE.getURemExpr(SE.getAddExpr(N, SE.getOne(N->getType())),
                                     SE.getConstant(-*Update));
    Value *After = Start->getIncomingValue(1 - I);
    auto *Exit = Prologue->getLatchCmpInst();
    return Exit && jeandle::hasStableBatchBase(Exit, A.Work) &&
           jeandle::hasStableBatchBase(After, A.Work) &&
           SE.getSCEVAtScope(After, L.getParentLoop()) ==
               SE.getMinusSCEV(N, Rem);
  }
  return false;
}

// A unit-stride int loop can become an i64 equality test after index
// widening. When unrolled by two, both lanes must still test the endpoint.
bool hasLoweredIntExit(Loop &L, jeandle::SafepointLoopAnalysis &A,
                       LazyValueInfo &LVI) {
  if (getIntLoopAttribute(&L, jeandle::Metadata::IntCounted) != 1)
    return false;
  auto *Pred = L.getLoopPredecessor();
  auto *Latch = L.getLoopLatch();
  auto *Cmp = L.getLatchCmpInst();
  if (!Pred || !Cmp || !Cmp->isEquality())
    return false;
  auto *Br = cast<BranchInst>(Latch->getTerminator());
  if (Br->getSuccessor(0) == Br->getSuccessor(1) ||
      Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_EQ) !=
          L.getHeader())
    return false;
  Value *Next = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
  if (!L.isLoopInvariant(Limit))
    std::swap(Next, Limit);
  Value *Counter;
  const APInt *Step;
  if (!L.isLoopInvariant(Limit) || !Next->getType()->isIntegerTy() ||
      !match(Next, m_Add(m_Value(Counter), m_APInt(Step))) ||
      (Step->getBitWidth() != 32 && Step->getBitWidth() != 64))
    return false;
  auto *IV = dyn_cast<PHINode>(Counter);
  if (!IV || IV->getParent() != L.getHeader())
    return false;
  if (Step->isNegative())
    return hasAlignedCountdown(L, *IV, *Step, Limit, A, LVI);
  if ((!Step->isOne() && *Step != 2) ||
      IV->getIncomingValueForBlock(Latch) != Next)
    return false;
  auto *Start = IV->getIncomingValueForBlock(Pred);
  if (!isGuaranteedNotToBeUndef(Start, nullptr, Cmp, &A.DT) ||
      !isGuaranteedNotToBeUndef(Limit, nullptr, Cmp, &A.DT))
    return false;
  auto Lo = LVI.getConstantRangeOnEdge(Start, Pred, L.getHeader());
  auto Hi = LVI.getConstantRangeOnEdge(Limit, Pred, L.getHeader());
  if (Hi.getUnsignedMax().ugt(INT32_MAX) || Lo.getUnsignedMax().ugt(INT32_MAX))
    return false;
  if (!Lo.icmp(ICmpInst::ICMP_ULT, Hi)) {
    Value *End;
    if (!match(Limit, m_c_SMax(m_Specific(Start), m_Value(End))) ||
        !A.SE.isLoopEntryGuardedByCond(
            &L, ICmpInst::ICMP_ULT, A.SE.getSCEV(Start), A.SE.getSCEV(End)) ||
        LVI.getConstantRangeOnEdge(End, Pred, L.getHeader())
            .getUnsignedMax()
            .ugt(INT32_MAX))
      return false;
  }
  if (Step->isOne())
    return true;
  for (BasicBlock *BB : L.blocks()) {
    if (!A.Work.spend())
      return false;
    auto *B = dyn_cast<BranchInst>(BB->getTerminator());
    if (!B || !B->isConditional() || !A.DT.dominates(BB, Latch))
      continue;
    auto *Test = dyn_cast<ICmpInst>(B->getCondition());
    if (Test && Test->isEquality() && Test->getOperand(1) == Limit &&
        match(Test->getOperand(0), m_AddLike(m_Specific(IV), m_One())) &&
        !L.contains(B->getSuccessor(Test->getPredicate() == ICmpInst::ICMP_NE)))
      return true;
  }
  return false;
}

// Unrolling may retain a range exit for each lane and use a separate
// unroll counter for the latch. A single equality is insufficient: every
// residue class must exit at the same ordered, stable int-sized endpoint.
static bool hasUnrolledRangeExit(Loop &L, jeandle::SafepointLoopAnalysis &A) {
  auto *Pred = L.getLoopPredecessor();
  auto *Latch = L.getLoopLatch();
  if (!Pred || !Latch)
    return false;
  for (PHINode &IV : L.getHeader()->phis()) {
    if (!A.Work.spend())
      return false;
    if (!IV.getType()->isIntegerTy(64))
      continue;
    auto Step =
        jeandle::getConstantAddStep(IV.getIncomingValueForBlock(Latch), &IV);
    if (!Step || !Step->isPowerOf2() || Step->isOne() || Step->ugt(64))
      continue;
    Value *Start = IV.getIncomingValueForBlock(Pred);
    if (!isGuaranteedNotToBeUndef(Start, nullptr, Pred->getTerminator(), &A.DT))
      continue;
    DenseMap<Value *, uint64_t> Lanes;
    for (BasicBlock *BB : L.blocks()) {
      if (!A.Work.spend())
        return false;
      auto *Br = dyn_cast<BranchInst>(BB->getTerminator());
      if (!Br || !Br->isConditional() || !A.DT.dominates(BB, Latch))
        continue;
      auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
      if (!Cmp || !Cmp->isEquality() ||
          L.contains(
              Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_NE)))
        continue;
      Value *Index = Cmp->getOperand(0), *End = Cmp->getOperand(1);
      if (!L.isLoopInvariant(End))
        continue;
      const APInt *Offset;
      unsigned Lane = 0;
      if (Index != &IV) {
        if (!match(Index, m_AddLike(m_Specific(&IV), m_APInt(Offset))) ||
            Offset->uge(*Step))
          continue;
        Lane = Offset->getZExtValue();
      }
      uint64_t &Mask = Lanes[End];
      Mask |= uint64_t(1) << Lane;
      if (Mask != maskTrailingOnes<uint64_t>(Step->getZExtValue()))
        continue;
      auto *Limit = A.SE.getSCEV(End);
      Value *Narrow;
      bool Ordered =
          A.SE.isKnownPredicate(ICmpInst::ICMP_ULE, A.SE.getSCEV(Start),
                                Limit) ||
          (match(Start, m_ZExt(m_Value(Narrow))) &&
           match(End, m_ZExt(m_c_UMax(m_Specific(Narrow), m_Value()))));
      if (Ordered && A.SE.getUnsignedRangeMax(Limit).ule(UINT32_MAX) &&
          jeandle::hasStableBatchBase(End, A.Work))
        return true;
    }
  }
  return false;
}

// Index widening can leave the exit in a different width from the
// recurrence. Check that every continuing iteration makes progress in
// a finite int range, even when unrolling added a separate latch counter.
static bool hasCheckedIntProgress(Loop &L, jeandle::SafepointLoopAnalysis &A) {
  auto *Pred = L.getLoopPredecessor();
  auto *Latch = L.getLoopLatch();
  if (!Pred || !Latch ||
      getIntLoopAttribute(&L, jeandle::Metadata::IntCounted) != 1)
    return false;
  for (PHINode &IV : L.getHeader()->phis()) {
    if (!A.Work.spend())
      return false;
    Value *Next = IV.getIncomingValueForBlock(Latch);
    Value *Start = IV.getIncomingValueForBlock(Pred);
    if (IV.getType()->isIntegerTy(32)) {
      // For an unrolled signed recurrence, require both lane updates to
      // advance by the same nonzero, invariant step without wrapping.
      Value *First, *Delta;
      auto *Cmp = L.getLatchCmpInst();
      if (Cmp && (Cmp->getOperand(0) == Next || Cmp->getOperand(1) == Next) &&
          match(Next, m_NSWAdd(m_Value(First), m_Value(Delta))) &&
          match(First, m_NSWAdd(m_Specific(&IV), m_Specific(Delta))) &&
          L.isLoopInvariant(Delta) &&
          jeandle::hasStableBatchBase(Delta, A.Work) &&
          jeandle::hasStableBatchBase(Start, A.Work) &&
          A.SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_NE,
                                        A.SE.getSCEV(Delta),
                                        A.SE.getZero(Delta->getType())))
        return true;
      // A decreasing index must leave the nonnegative interval. Crossing
      // zero with a negative signed step cannot wrap to another valid index.
      const APInt *Step;
      auto *Br = dyn_cast<BranchInst>(L.getHeader()->getTerminator());
      Value *Length;
      if (match(Next, m_Add(m_Specific(&IV), m_APInt(Step))) &&
          Step->isNegative() && Br && Br->isConditional() &&
          !L.contains(Br->getSuccessor(1)) &&
          match(Br->getCondition(),
                m_SpecificICmp(ICmpInst::ICMP_ULT, m_Specific(&IV),
                               m_Value(Length))) &&
          A.SE.getUnsignedRangeMax(A.SE.getSCEV(Length)).ule(INT32_MAX) &&
          jeandle::hasStableBatchBase(Start, A.Work))
        return true;
      continue;
    }
    // Positive, nonwrapping widened updates increase the IV by at
    // least one. The trunc nuw used by the latch keeps each next IV in
    // the unsigned i32 range on every defined continuing path.
    auto *Cmp = L.getLatchCmpInst();
    Value *First, *Stride, *Step;
    if (!IV.getType()->isIntegerTy(64) || !Cmp ||
        !jeandle::hasStableBatchBase(Start, A.Work) ||
        !Cmp->getOperand(0)->getType()->isIntegerTy(32) ||
        !match(Next, m_NUWAdd(m_Value(First), m_Value(Stride))) ||
        (First != &IV &&
         !match(First, m_NUWAdd(m_Specific(&IV), m_Specific(Stride)))) ||
        !match(Stride, m_ZExt(m_Value(Step))) ||
        !Step->getType()->isIntegerTy(32) || !L.isLoopInvariant(Step) ||
        !jeandle::hasStableBatchBase(Step, A.Work) ||
        !A.SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_SGT,
                                       A.SE.getSCEV(Step),
                                       A.SE.getZero(Step->getType())))
      continue;
    for (Value *V : Cmp->operands())
      if (auto *T = dyn_cast<TruncInst>(V);
          T && T->hasNoUnsignedWrap() && T->getOperand(0) == Next)
        return true;
  }
  return false;
}

bool hasBoundedLoweredLoop(Loop &L, jeandle::SafepointLoopAnalysis &A,
                           LazyValueInfo &LVI) {
  uint64_t Budget = jeandle::getBatchTripCountLimit(L);
  if (!Budget)
    return hasLoweredIntExit(L, A, LVI) ||
           hasBoundedMaskedCount(L, A, LVI, UINT32_MAX) ||
           hasCheckedIntProgress(L, A) || hasUnrolledRangeExit(L, A) ||
           (getIntLoopAttribute(&L, jeandle::Metadata::LeafIntrinsicLoop) ==
                1 &&
            jeandle::loopWithinPollBudget(L, A.SE));
  if (!jeandle::isStripMiningEnabled() &&
      jeandle::backedgeCountProvablyLessThan(L, Budget, A.SE))
    return true;
  return hasWidenedBatch(L, A, Budget) || hasDecreasingBatch(L, A, Budget) ||
         hasBoundedMaskedCount(L, A, LVI, Budget) ||
         A.hasBoundedBatchTripCount(L, Budget) ||
         isBoundedUnrolledLoop(L, A, LVI, Budget);
}

} // namespace

SafepointCoverageCheck llvm::jeandle::getSafepointCoverageCheck() {
  return CoverageCheck;
}

bool llvm::jeandle::shouldVerifyLoweredSafepoints() {
  return CoverageCheck != SafepointCoverageCheck::Off &&
         CoverageCheck.getNumOccurrences() != 0;
}

void SafepointCoverageVerifier::printPipeline(
    raw_ostream &OS, function_ref<StringRef(StringRef)>) {
  OS << (AfterLowering ? "verify<jeandle-lowered-safepoint-coverage>"
                       : "verify<jeandle-safepoint-coverage>");
}

PreservedAnalyses SafepointCoverageVerifier::run(Function &F,
                                                 FunctionAnalysisManager &AM) {
  if (CoverageCheck == SafepointCoverageCheck::Off ||
      !jeandle::isRootJavaMethodFunction(F))
    return PreservedAnalyses::all();

  auto &LI = AM.getResult<LoopAnalysis>(F);
  jeandle::SafepointWorkBudget Work;
  auto &SE = AM.getResult<ScalarEvolutionAnalysis>(F);
  auto &DT = AM.getResult<DominatorTreeAnalysis>(F);

  auto *LVI = AfterLowering ? &AM.getResult<LazyValueAnalysis>(F) : nullptr;
  jeandle::SafepointLoopAnalysis A(LI, DT, SE, Work, LVI);
  bool Broken = false;
  for (Loop *L : LI.getLoopsInPreorder()) {
    SmallVector<BasicBlock *, 4> Latches;
    L->getLoopLatches(Latches);
    bool Covered = false;
    if (A.checkLoop(*L) && !Latches.empty()) {
      Covered = A.hasCoverage(*L) || A.isExempt(*L);
      if (!Covered && AfterLowering)
        Covered =
            coveredBefore(*L, Latches, Work) ||
            (A.isInnermostJavaLoop(*L) && (hasPollingCounter(*L, DT, Work) ||
                                           hasBoundedLoweredLoop(*L, A, *LVI)));
    }

    if (Work.exhausted())
      break;
    if (Covered) {
      LLVM_DEBUG(dbgs() << "  covered: loop " << L->getHeader()->getName()
                        << " in " << F.getName() << "\n");
      continue;
    }
    Broken = true;
    errs() << "SafepointCoverageVerifier: loop with header '"
           << L->getHeader()->getName() << "' in function '" << F.getName()
           << "' has an uncovered backedge path and no provable trip bound\n";
  }

  if (!Work.exhausted()) {
    ReversePostOrderTraversal<const Function *> RPOT(&F);
    if (containsIrreducibleCFG<const BasicBlock *>(RPOT, LI) &&
        !coversIrreducibleCycles(RPOT, DT, AfterLowering, Work) &&
        !Work.exhausted()) {
      errs() << "SafepointCoverageVerifier: irreducible CFG with a poll-free "
                "cycle in function '"
             << F.getName() << "'\n";
      Broken = true;
    }
  }
  if (Work.exhausted())
    errs() << "SafepointCoverageVerifier: coverage not verified for '"
           << F.getName() << "': analysis budget exhausted\n";
  if (CoverageCheck == SafepointCoverageCheck::Fatal) {
    if (Broken)
      report_fatal_error("Jeandle safepoint coverage verification failed");
    // An explicit strict check also requires that the proof finish. A
    // default debug JIT can reach its analysis limit on valid Java methods.
    if (Work.exhausted() && CoverageCheck.getNumOccurrences())
      report_fatal_error("Jeandle safepoint coverage verification incomplete");
  }
  return PreservedAnalyses::all();
}
