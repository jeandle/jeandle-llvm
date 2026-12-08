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
#include "llvm/IR/Jeandle/JeandleUtils.h"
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
      } else if (auto *P = dyn_cast<PHINode>(U.get());
                 P && Merge == &Phi && P != &Phi && P->getParent() == Pred) {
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

// InstCombine may turn the entry test on a clamped trip count into one on
// its source IV. Reevaluate the clamp using the IV range on this edge.
bool hasMinimumClampedCount(Value *Count, Type *CompareTy, ConstantInt *Step,
                            BasicBlock *Pred, BasicBlock *Header,
                            LazyValueInfo &LVI) {
  Value *IV;
  ConstantInt *End, *Cap;
  if (!match(Count, m_Trunc(m_Intrinsic<Intrinsic::umin>(
                        m_Sub(m_ConstantInt(End), m_SExt(m_Value(IV))),
                        m_ConstantInt(Cap)))))
    return false;
  ConstantRange Start = LVI.getConstantRangeOnEdge(IV, Pred, Header);
  if (Start.isEmptySet())
    return false;
  ConstantRange Distance =
      ConstantRange(End->getValue()).sub(Start.signExtend(End->getBitWidth()));
  ConstantRange Chunk = Distance.umin(ConstantRange(Cap->getValue()))
                            .truncate(Count->getType()->getIntegerBitWidth())
                            .zextOrTrunc(CompareTy->getIntegerBitWidth());
  return Chunk.getUnsignedMin().uge(
      Step->getValue().zextOrTrunc(Chunk.getBitWidth()));
}

// A runtime-unrolled loop can start after a separate remainder loop. Recover
// its start on both incoming edges: Base when the remainder is zero and
// Base + (Chunk % Step) on exit from the prologue. The main loop then reaches
// Base + Chunk after exactly floor(Chunk / Step) iterations.
bool isBoundedUnrolledLoop(Loop &L, LoopInfo &LI, ScalarEvolution &SE,
                           DominatorTree &DT, LazyValueInfo &LVI,
                           jeandle::SafepointWorkBudget &Work) {
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Pred = L.getLoopPredecessor();
  if (!Latch || !Pred || !L.isInnermost() || !jeandle::isStripMiningEnabled())
    return false;
  auto *Br = dyn_cast<BranchInst>(Latch->getTerminator());
  if (!Br || !Br->isConditional())
    return false;
  auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
  if (!Cmp || !Cmp->isEquality() ||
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
    auto ChecksNext = [&](Value *V) {
      return V == Next || match(V, m_Trunc(m_Specific(Next)));
    };
    Value *Limit = ChecksNext(Cmp->getOperand(0))   ? Cmp->getOperand(1)
                   : ChecksNext(Cmp->getOperand(1)) ? Cmp->getOperand(0)
                                                    : nullptr;
    if (!Limit || !L.isLoopInvariant(Limit))
      continue;
    ConstantInt *Step = nullptr;
    if (!match(Next, m_Add(m_Specific(&IV), m_ConstantInt(Step))) ||
        !Step->getValue().isPowerOf2() || Step->isOne() ||
        !Step->getValue().isIntN(Limit->getType()->getIntegerBitWidth()))
      continue;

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
      uint64_t Budget = jeandle::getLoopStripMiningIter();
      bool WithinBudget = SE.getUnsignedRangeMax(Chunk).ule(Budget);
      // trunc nuw has a nonnegative source on every defined execution. An
      // upper signed bound on that source also bounds the unsigned result.
      if (!WithinBudget &&
          match(Count, m_Intrinsic<Intrinsic::umax>(m_Value(A), m_One()))) {
        if (auto *Trunc = dyn_cast<TruncInst>(A);
            Trunc && Trunc->hasNoUnsignedWrap())
          WithinBudget = SE.getSignedRangeMax(SE.getSCEV(Trunc->getOperand(0)))
                             .ule(Budget);
      }
      if (!WithinBudget)
        continue;
      const SCEV *S = InCompareType(Step);
      const SCEV *Rem = SE.getURemExpr(Chunk, S);
      if (!SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_UGE, Chunk, S) &&
          !hasMinimumClampedCount(Count, Limit->getType(), Step, Pred,
                                  L.getHeader(), LVI)) {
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
            !APInt::isSameValue(Min->getValue(), Step->getValue()))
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
                  !match(Test->getOperand(1), m_Zero()) ||
                  !DT.dominates(Test->getOperand(0), BB->getTerminator()) ||
                  InCompareType(Test->getOperand(0)) != Rem)
                continue;
              auto *C = dyn_cast_or_null<ConstantInt>(LVI.getConstantOnEdge(
                  Test->getOperand(0), BB, Start->getParent()));
              if (C && V == SE.getAddExpr(Base, InCompareType(C)))
                return true;
            }
            return false;
          }))
        return true;
    }
  }
  return false;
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

  jeandle::SafepointLoopAnalysis A(LI, DT, SE, Work);
  bool Broken = false;
  for (Loop *L : LI.getLoopsInPreorder()) {
    SmallVector<BasicBlock *, 4> Latches;
    L->getLoopLatches(Latches);
    bool Covered =
        A.checkLoop(*L) && !Latches.empty() &&
        (A.hasCoverage(*L) || A.isExempt(*L) ||
         (AfterLowering &&
          (coveredBefore(*L, Latches, Work) ||
           hasPollingCounter(*L, DT, Work) ||
           jeandle::hasBoundedBatchTripCount(*L, SE, DT, Work) ||
           isBoundedUnrolledLoop(*L, LI, SE, DT,
                                 AM.getResult<LazyValueAnalysis>(F), Work))));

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
