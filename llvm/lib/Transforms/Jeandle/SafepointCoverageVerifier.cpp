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
/// Verifies that every natural loop either reaches a safepoint on every
/// backedge path or has a SCEV-provable finite bound accepted by the poll
/// elimination policy. Strip-mined inner loops require a current numerical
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

// A request must reach the handler on the armed edge. The marker identifies
// HotSpot's poll word and bit, not an exemption for any loop containing it.
bool isLoweredPoll(const BasicBlock &BB) {
  auto *Br = dyn_cast<BranchInst>(BB.getTerminator());
  if (!Br || !Br->isConditional())
    return false;
  Value *Bits = Br->getCondition();
  ConstantInt *Mask = nullptr;
  unsigned Slow = 0;
  if (auto *Cmp = dyn_cast<ICmpInst>(Bits)) {
    if (!Cmp->isEquality() || !match(Cmp->getOperand(1), m_Zero()) ||
        !match(Cmp->getOperand(0), m_And(m_Value(Bits), m_ConstantInt(Mask))))
      return false;
    Slow = Cmp->getPredicate() == ICmpInst::ICMP_EQ;
  } else if (!match(Bits, m_Trunc(m_Value(Bits)))) {
    return false;
  }
  auto *Load = dyn_cast<LoadInst>(Bits);
  if (!Load || !Load->isVolatile() || Load->getParent() != &BB ||
      Load->getPointerAddressSpace() != jeandle::TLSAddrSpace)
    return false;
  MDNode *MD = Load->getMetadata(jeandle::Metadata::PollWord);
  auto *Bit = MD && MD->getNumOperands() == 1
                  ? mdconst::dyn_extract<ConstantInt>(MD->getOperand(0))
                  : nullptr;
  if (!Bit || Bit->getType() != Load->getType() ||
      !Bit->getValue().isPowerOf2() || (Mask ? Mask != Bit : !Bit->isOne()))
    return false;
  return llvm::any_of(*Br->getSuccessor(Slow), [](const Instruction &I) {
    auto *CB = dyn_cast<CallBase>(&I);
    return CB && CB->getCalledFunction() &&
           CB->getCalledFunction()->getName() == "safepoint_handler" &&
           jeandle::isGuaranteedSafepointCall(I);
  });
}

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
    if (llvm::any_of(*BB, jeandle::isSafepoint) || isLoweredPoll(*BB))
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
        !(AfterLowering && isLoweredPoll(*BB)))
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
  if (!L.isInnermost() || !jeandle::isStripMiningEnabled())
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
    if (Bin->getOpcode() == Instruction::Sub ||
        Bin->getOpcode() == Instruction::Add)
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

// A runtime-unrolled loop can start after a separate remainder loop. Recover
// its start on both incoming edges: Base when the remainder is zero and
// Base + (Chunk % Step) on exit from the prologue. The main loop then reaches
// Base + Chunk after exactly floor(Chunk / Step) iterations.
bool isBoundedUnrolledLoop(Loop &L, LoopInfo &LI, ScalarEvolution &SE,
                           DominatorTree &DT, LazyValueInfo &LVI,
                           jeandle::SafepointWorkBudget &Work,
                           uint64_t Budget) {
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Pred = L.getLoopPredecessor();
  if (!Budget || !Latch || !Pred || !L.isInnermost())
    return false;
  auto *Br = dyn_cast<BranchInst>(Latch->getTerminator());
  if (!Br || !Br->isConditional())
    return false;
  auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
  if (!Cmp || !Cmp->isEquality() ||
      !Cmp->getOperand(0)->getType()->isIntegerTy() ||
      Br->getSuccessor(0) == Br->getSuccessor(1) ||
      Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_EQ) !=
          L.getHeader())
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

    // Widening an unsigned non-wrapping sum distributes over its operands.
    auto *Ext = dyn_cast<ZExtInst>(Limit);
    auto *Sum = dyn_cast<BinaryOperator>(Ext ? Ext->getOperand(0) : Limit);
    if (!Sum || Sum->getOpcode() != Instruction::Add ||
        (Ext && !Sum->hasNoUnsignedWrap()))
      continue;
    auto InCompareType = [&](Value *V) {
      return SE.getTruncateOrZeroExtend(SE.getSCEV(V), Limit->getType());
    };
    for (unsigned I : {0u, 1u}) {
      const SCEV *Base = InCompareType(Sum->getOperand(I));
      Value *Count = Sum->getOperand(1 - I);
      const SCEV *Chunk = InCompareType(Count);
      // Match the prologue's widened umax even if O3 narrowed the final
      // chunk calculation before adding it to the outer IV.
      Value *A, *B;
      if (match(Count, m_Intrinsic<Intrinsic::umax>(m_Value(A), m_Value(B))))
        Chunk = SE.getUMaxExpr(InCompareType(A), InCompareType(B));
      uint64_t MaxCount = Budget - LastLane;
      APInt Upper = SE.getUnsignedRangeMax(Chunk);
      bool WithinBudget = Upper.ule(MaxCount);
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
      const SCEV *Rem = SE.getURemExpr(TripCount, S);
      auto *MinCount =
          ConstantInt::get(Step->getContext(), Step->getValue() - LastLane);
      if (!SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_UGE, Chunk,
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
        if (P != ICmpInst::ICMP_UGE || !Min ||
            !APInt::isSameValue(Min->getValue(), MinCount->getValue()))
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
      if (llvm::all_of(Start->incoming_values(), [&](const Use &Incoming) {
            const SCEV *V = SE.getSCEV(Incoming.get());
            BasicBlock *BB = Start->getIncomingBlock(Incoming);
            Loop *Prologue = LI.getLoopFor(BB);
            if (Prologue && Prologue->getParentLoop() == L.getParentLoop() &&
                Prologue->getExitingBlock() == BB &&
                Prologue->getUniqueExitBlock() == Start->getParent())
              V = SE.getSCEVAtScope(V, L.getParentLoop());
            V = SE.getTruncateOrZeroExtend(V, Limit->getType());
            if (V == SE.getAddExpr(Base, Rem))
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
                  !DT.dominates(Test->getOperand(0), BB->getTerminator()))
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
                  SE.getTruncateOrZeroExtend(TripCount, LowTy),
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

// A post-tested remainder loop is short only when its target is nonzero.
// On an inclusive batch LLVM often tests (count & mask) != mask on entry,
// then counts to ((count + 1) & mask).
bool hasBoundedRemainder(Loop &L, ScalarEvolution &SE, uint64_t Budget) {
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
  const APInt *Mask;
  if (!L.isLoopInvariant(Limit) ||
      !match(Limit, m_c_And(m_Value(), m_APInt(Mask))) || !Mask->isMask() ||
      Mask->ugt(Budget) || !match(Next, m_c_Add(m_Value(Counter), m_One())))
    return false;
  auto *Phi = dyn_cast<PHINode>(Counter);
  if (!Phi || Phi->getParent() != L.getHeader() ||
      Phi->getIncomingValueForBlock(Latch) != Next ||
      !match(Phi->getIncomingValueForBlock(Pred), m_Zero()))
    return false;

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

bool hasBoundedLoweredLoop(Loop &L, jeandle::SafepointLoopAnalysis &A,
                           LazyValueInfo &LVI) {
  if (!L.isInnermost())
    return false;
  uint64_t Budget = jeandle::getLoopStripMiningIter();
  if (!Budget) {
    if (getIntLoopAttribute(&L, jeandle::Metadata::LeafIntrinsicLoop) == 1 &&
        jeandle::loopWithinPollBudget(L, A.SE))
      return true;
    int Limit = getIntLoopAttribute(&L, jeandle::Metadata::LongCountedInner);
    if (Limit < 2 || Limit > INT32_MAX - 2)
      return false;
    Budget = Limit;
    if (jeandle::backedgeCountProvablyLessThan(L, Budget, A.SE))
      return true;
  }
  return hasBoundedRemainder(L, A.SE, Budget) ||
         jeandle::hasBoundedBatchTripCount(L, A.SE, A.DT, A.Work) ||
         isBoundedUnrolledLoop(L, A.LI, A.SE, A.DT, LVI, A.Work, Budget);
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
    bool Covered = A.checkLoop(*L) && !Latches.empty() &&
                   (A.hasCoverage(*L) || A.isExempt(*L) ||
                    (AfterLowering && (coveredBefore(*L, Latches, Work) ||
                                       hasPollingCounter(*L, DT, Work) ||
                                       hasBoundedLoweredLoop(*L, A, *LVI))));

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
