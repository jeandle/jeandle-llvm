//===- SafepointStripMining.cpp - Jeandle safepoint strip mining ---------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/SafepointStripMining.h"
#include "LoopInduction.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/MemorySSA.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/BasicBlock.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/ConstantRange.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Intrinsics.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/IR/ValueMap.h"
#include "llvm/Support/Debug.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Scalar/IndVarSimplify.h"
#include "llvm/Transforms/Scalar/LoopPassManager.h"
#include "llvm/Transforms/Scalar/LoopUnrollPass.h"
#include "llvm/Transforms/Scalar/SimplifyCFG.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/LoopUtils.h"

using namespace llvm;

#define DEBUG_TYPE "safepoint-strip-mining"

namespace {

using jeandle::canProveExclusiveNoWrap;
using jeandle::canProveInclusiveNoWrap;
using jeandle::getConstantAddStep;
using jeandle::isSafepointPoll;
using jeandle::StripMineStrideOverflowWidenBits;

constexpr unsigned VersioningCloneBudget = 400;
constexpr StringRef InclusiveSlowPathMD = jeandle::Metadata::InclusiveSlowPath;

[[maybe_unused]] StringRef modeName(SafepointStripMiningMode Mode) {
  switch (Mode) {
  case SafepointStripMiningMode::StripMining:
    return "strip-mining";
  case SafepointStripMiningMode::LongCountedLoop:
    return "long-counted-loop";
  case SafepointStripMiningMode::InclusiveLoopVersioning:
    return "inclusive-loop-versioning";
  }
  llvm_unreachable("unknown SafepointStripMiningMode");
}

// ===--------------------------------------------------------------------===//
// Strip mining for unbounded / large counted loops.
//
// A loop whose trip count is not provably within the chunk budget can't have
// its back-edge poll deleted without leaving the loop naked. Following C2's
// OuterStripMinedLoopNode, wrap the loop in an outer loop that iterates the
// original IV space in batches of N: the inner loop runs poll-free (so it can
// vectorize / LICM / widen its IV) and a single poll on the outer back-edge
// keeps time-to-safepoint bounded to N inner iterations.
//
// The poll is cloned onto the outer latch. Its actual source SSA operands
// are carried through boundary PHIs, preserving current, next and derived
// values without reconstructing their expressions.
// ===--------------------------------------------------------------------===//

struct IVInfo {
  PHINode *Phi;
  Value *ComparedValue;
  // Strip mining needs the exact step. An int loop limit guard can use
  // the largest possible increment while leaving the actual add intact.
  APInt Step;
  const SCEVAddRecExpr *AR;
};

// InstCombine can move a constant latch comparison back through the
// increment. Restore a strict comparison of the carried value, including
// the last iteration where the old increment might have been unused.
static bool normalizeLatch(Loop &L, ScalarEvolution &SE, DominatorTree &DT,
                           bool LongCounted) {
  auto *Cmp = L.getLatchCmpInst();
  if (!Cmp || !Cmp->hasOneUse() || !L.isInnermost() ||
      !L.isLoopSimplifyForm() || Cmp->getParent() != L.getLoopLatch())
    return false;
  auto *Phi = dyn_cast<PHINode>(Cmp->getOperand(0));
  auto *Bound = dyn_cast<ConstantInt>(Cmp->getOperand(1));
  if (!Phi || Phi->getParent() != L.getHeader() || !Bound ||
      !(Phi->getType()->isIntegerTy(64) ||
        (!LongCounted && Phi->getType()->isIntegerTy(32))))
    return false;
  auto *Latch = L.getLoopLatch();
  auto *Br = cast<BranchInst>(Latch->getTerminator());
  bool ExitOnTrue = !L.contains(Br->getSuccessor(0));
  if (ExitOnTrue == !L.contains(Br->getSuccessor(1)))
    return false;
  auto *Next = dyn_cast<BinaryOperator>(Phi->getIncomingValueForBlock(Latch));
  if (!Next)
    return false;
  auto Step = getConstantAddStep(Next, Phi);
  if (!Step)
    return false;

  auto Pred = ExitOnTrue ? Cmp->getInversePredicate() : Cmp->getPredicate();
  if (Cmp->hasSameSign())
    Pred = ICmpInst::getSignedPredicate(Pred);
  bool Increasing = Step->isStrictlyPositive();
  auto Strict = Increasing ? ICmpInst::ICMP_SLT : ICmpInst::ICMP_SGT;
  auto Inclusive = ICmpInst::getNonStrictPredicate(Strict);
  if (Pred != Strict && Pred != Inclusive &&
      !(Pred == ICmpInst::ICMP_NE && Step->abs().isOne()))
    return false;

  unsigned BW = Step->getBitWidth();
  APInt Shifted = Bound->getValue().sext(BW + 2) + Step->sext(BW + 2);
  APInt Unit(BW + 2, 1);
  if (Pred == Inclusive)
    Shifted += Increasing ? Unit : -Unit;
  // The first header IV and each subsequent one satisfy IV < Shifted
  // (or IV > Shifted). The most extreme final update must fit as well.
  APInt Last = Shifted + Step->sext(BW + 2) + (Increasing ? -Unit : Unit);
  if (!Shifted.isSignedIntN(BW) || !Last.isSignedIntN(BW))
    return false;
  Value *Start = Phi->getIncomingValueForBlock(L.getLoopPreheader());
  // The rewritten branch consumes Next even on the exiting iteration.
  // For nuw adds a nonnegative start and positive step keep every update
  // in [0, Last], so the signed upper bound also rules out unsigned wrap.
  if (Next->hasNoUnsignedWrap() &&
      (!Increasing ||
       !SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_SGE, SE.getSCEV(Start),
                                    SE.getZero(Start->getType()))))
    return false;
  Constant *Limit = ConstantInt::get(Phi->getType(), Shifted.trunc(BW));
  if (!isGuaranteedNotToBeUndef(Start, nullptr, Cmp, &DT) ||
      !SE.isLoopEntryGuardedByCond(&L, Strict, SE.getSCEV(Start),
                                   SE.getSCEV(Limit)))
    return false;

  SE.forgetLoop(&L);
  Cmp->moveBefore(Br->getIterator());
  Cmp->setSameSign(false);
  Cmp->setOperand(0, Next);
  Cmp->setOperand(1, Limit);
  Cmp->setPredicate(ExitOnTrue ? ICmpInst::getInversePredicate(Strict)
                               : Strict);
  Next->setHasNoSignedWrap();
  return true;
}

// Tie the induction to the post-increment exit test so a loop with several
// affine recurrences uses the one that drives the exit.
std::optional<IVInfo> findIntInduction(Loop *L, ICmpInst *ExitCmp,
                                       ScalarEvolution &SE,
                                       bool AllowBoundedStep = false) {
  PHINode *Phi = L->getInductionVariable(SE);
  if (!Phi)
    return std::nullopt;

  Value *LatchValue = Phi->getIncomingValueForBlock(L->getLoopLatch());
  Value *Op0 = ExitCmp->getOperand(0);
  Value *Op1 = ExitCmp->getOperand(1);
  Value *Limit = nullptr;
  Value *ComparedValue = nullptr;
  if (Op0 == LatchValue) {
    Limit = Op1;
    ComparedValue = Op0;
  } else if (Op1 == LatchValue) {
    Limit = Op0;
    ComparedValue = Op1;
  } else {
    return std::nullopt;
  }
  if (!SE.isLoopInvariant(SE.getSCEV(Limit), L))
    return std::nullopt;
  const auto *AR = dyn_cast<SCEVAddRecExpr>(SE.getSCEV(Phi));
  if (!AR || AR->getLoop() != L || !AR->isAffine())
    return std::nullopt;

  auto Step = getConstantAddStep(LatchValue, Phi);
  if (!Step) {
    auto *Update = dyn_cast<BinaryOperator>(LatchValue);
    if (!AllowBoundedStep || !Update)
      return std::nullopt;
    auto Stride = jeandle::InductionStep::match(Update, Phi);
    if (!Stride || Stride->Subtract || !L->isLoopInvariant(Stride->Operand) ||
        !isGuaranteedNotToBeUndef(Stride->Operand))
      return std::nullopt;

    // Versioning freezes unstable endpoints and rewrites their in-loop uses.
    // A frozen poison value need not satisfy the original stride range.
    Value *Init = Phi->getIncomingValueForBlock(L->getLoopPreheader());
    if ((Stride->Operand == Init || Stride->Operand == Limit) &&
        !isGuaranteedNotToBeUndefOrPoison(Stride->Operand))
      return std::nullopt;
    ConstantRange Range = SE.getSignedRange(SE.getSCEV(Stride->Operand));
    if (!Range.getSignedMin().isStrictlyPositive())
      return std::nullopt;
    Step = Range.getSignedMax();
  }
  return IVInfo{Phi, ComparedValue, *Step, AR};
}

// Relational predicates are handled directly. eq/ne loops are accepted here so
// checkStripMineShape can support the `i != limit` counted-loop subset when the
// continue predicate normalizes to NE and the step is exactly +/-1.
bool isAcceptablePredicate(ICmpInst::Predicate P) {
  return ICmpInst::isRelational(P) || P == ICmpInst::ICMP_EQ ||
         P == ICmpInst::ICMP_NE;
}

struct StripMineShape {
  BasicBlock *Preheader, *Header, *Latch, *ExitingBB, *ExitBB;
  BranchInst *ExitingBr;
  Value *ResumeIV;
  unsigned ExitSuccessorIdx;
  unsigned LimitOperandIdx;
  bool Increasing;
  bool Inclusive; // ContinuePredicate is *LE / *GE (runs one extra iteration)
  bool FirstIterationGuaranteed;
  ICmpInst::Predicate ContinuePredicate;
};

// Narrow preconditions kept simple so the CFG surgery is auditable:
// LoopSimplify form, a single primary counted exit whose conditional branch is
// ExitCmp (ordinary side exits are permitted alongside it), a relational
// predicate whose direction matches the step sign, and the IV phi compared
// directly against a loop-invariant limit.
std::optional<StripMineShape> checkStripMineShape(Loop *L, const IVInfo &IV,
                                                  ICmpInst *ExitCmp,
                                                  ScalarEvolution &SE,
                                                  DominatorTree &DT,
                                                  bool GuardNE = false) {
  // LoopSimplify form is defined as having a preheader, a single latch, and
  // dedicated exits, so getLoopPreheader()/getLoopLatch() are non-null here.
  if (!L->isLoopSimplifyForm())
    return std::nullopt;
  BasicBlock *Preheader = L->getLoopPreheader();
  BasicBlock *Header = L->getHeader();
  BasicBlock *Latch = L->getLoopLatch();

  // The surgery reroutes the preheader's branch into the new outer preheader.
  // LoopSimplify gives the preheader a single successor but not necessarily a
  // plain BranchInst terminator (a callbr could reach the header), so require
  // one here — before any mutation — rather than cast blindly mid-surgery.
  if (!isa<BranchInst>(Preheader->getTerminator()))
    return std::nullopt;

  // The surgery rewires the primary counted exit only. Any other exit edge
  // already leaves the current loop and, after wrapping, the strip-mined nest,
  // so it is not part of the long-running back-edge path that needs bounded
  // TTSP coverage; keep it and its exit state untouched. This mirrors C2
  // CountedLoop's "1 trip-counter exit path and maybe other exit paths"
  // contract.
  BasicBlock *ExitingBB = ExitCmp->getParent();
  SmallVector<BasicBlock *, 4> ExitingBBs;
  L->getExitingBlocks(ExitingBBs);
  if (!llvm::is_contained(ExitingBBs, ExitingBB))
    return std::nullopt;

  // LoopRotate delivers a latch-exit (post-increment) loop: the counted test
  // lives in the latch and compares the latch-carried next value against a
  // loop-invariant limit. A loop that did not rotate into this shape has no
  // latch compare (buildStripMinePlan's getLatchCmpInst returned null) and
  // never reaches here, so only the latch-carried next-value compare is
  // handled.
  Value *LatchIV = IV.Phi->getIncomingValueForBlock(Latch);
  if (ExitingBB != Latch)
    return std::nullopt;
  auto *LatchNextInst = dyn_cast<Instruction>(LatchIV);
  if (!LatchNextInst || !L->contains(LatchNextInst))
    return std::nullopt;

  auto *Br = dyn_cast<BranchInst>(ExitingBB->getTerminator());
  if (!Br || !Br->isConditional() || Br->getCondition() != ExitCmp)
    return std::nullopt;

  unsigned ExitSuccIdx = 0;
  BasicBlock *ExitBB = nullptr;
  for (unsigned I = 0; I < Br->getNumSuccessors(); ++I) {
    if (!L->contains(Br->getSuccessor(I))) {
      if (ExitBB)
        return std::nullopt; // more than one exit edge from this branch
      ExitBB = Br->getSuccessor(I);
      ExitSuccIdx = I;
    }
  }
  if (!ExitBB)
    return std::nullopt;

  // Normalise branch polarity: reason in terms of the predicate that is true
  // when we should *continue* the inner batch, so exit-on-true and
  // exit-on-false shapes are handled on equal footing.
  bool ExitOnTrue = (ExitSuccIdx == 0);
  ICmpInst::Predicate ContinuePred =
      ExitOnTrue ? ICmpInst::getInversePredicate(ExitCmp->getPredicate())
                 : ExitCmp->getPredicate();

  unsigned LimitIdx;
  bool ComparedOnRHS = false;
  if (ExitCmp->getOperand(0) == IV.ComparedValue)
    LimitIdx = 1;
  else if (ExitCmp->getOperand(1) == IV.ComparedValue) {
    LimitIdx = 0;
    ComparedOnRHS = true;
  } else {
    return std::nullopt;
  }
  // The outer loop reuses the SSA value itself, not its SCEV. An
  // invariant expression can still be defined inside the original loop.
  if (!DT.dominates(ExitCmp->getOperand(LimitIdx), Preheader->getTerminator()))
    return std::nullopt;
  if (ComparedOnRHS)
    ContinuePred = ICmpInst::getSwappedPredicate(ContinuePred);

  bool CanonicalizedNE = ContinuePred == ICmpInst::ICMP_NE;
  if (CanonicalizedNE) {
    if (!IV.Step.abs().isOne())
      return std::nullopt;
    ContinuePred =
        IV.Step.isStrictlyPositive() ? ICmpInst::ICMP_SLT : ICmpInst::ICMP_SGT;
  }

  bool Increasing, Inclusive;
  switch (ContinuePred) {
  case ICmpInst::ICMP_SLT:
  case ICmpInst::ICMP_ULT:
    Increasing = true;
    Inclusive = false;
    break;
  case ICmpInst::ICMP_SLE:
  case ICmpInst::ICMP_ULE:
    Increasing = true;
    Inclusive = true;
    break;
  case ICmpInst::ICMP_SGT:
  case ICmpInst::ICMP_UGT:
    Increasing = false;
    Inclusive = false;
    break;
  case ICmpInst::ICMP_SGE:
  case ICmpInst::ICMP_UGE:
    Increasing = false;
    Inclusive = true;
    break;
  default:
    return std::nullopt;
  }
  if (Increasing != IV.Step.isStrictlyPositive())
    return std::nullopt; // step direction conflicts with predicate direction

  // The limit's loop-invariance is already established by findIntInduction
  // (SE.isLoopInvariant(SE.getSCEV(Limit), L)); no need to re-check here.

  const SCEV *Start = IV.AR->getStart();
  const SCEV *Limit = SE.getSCEV(ExitCmp->getOperand(LimitIdx));
  bool FirstIterationGuaranteed =
      SE.isLoopEntryGuardedByCond(L, ContinuePred, Start, Limit);
  // NE is equivalent to the normalized relational predicate only when the
  // entry order and unit step prove that the IV reaches the limit without
  // passing it. A post-tested skeleton preserves the mandatory first
  // iteration, but it cannot supply that reachability proof.
  if (CanonicalizedNE && !FirstIterationGuaranteed && !GuardNE) {
    // IRCE can constrain the limit to umin(length, count), with each
    // operand known positive on a different dominating entry edge.
    auto UnsignedPred = ICmpInst::getUnsignedPredicate(ContinuePred);
    auto Guards = ScalarEvolution::LoopGuards::collect(L, SE);
    const SCEV *GuardedStart = SE.applyLoopGuards(Start, Guards);
    const SCEV *GuardedLimit = SE.applyLoopGuards(Limit, Guards);
    if (!SE.isKnownPredicate(UnsignedPred, GuardedStart, GuardedLimit) &&
        !SE.isLoopEntryGuardedByCond(L, UnsignedPred, Start, Limit))
      return std::nullopt;
    ContinuePred = UnsignedPred;
    FirstIterationGuaranteed = true;
  }
  if (FirstIterationGuaranteed) {
    Instruction *Point = Preheader->getTerminator();
    Value *EntryIV = IV.Phi->getIncomingValueForBlock(Preheader);
    Value *EntryLimit = ExitCmp->getOperand(LimitIdx);
    bool NonUndef = isGuaranteedNotToBeUndef(EntryIV, nullptr, Point, &DT) &&
                    isGuaranteedNotToBeUndef(EntryLimit, nullptr, Point, &DT);
    // Equality needs the entry order to hold for the actual latch operands.
    if (CanonicalizedNE && !NonUndef)
      return std::nullopt;
    // A freeze can choose a value outside the ordered range for poison or
    // undef. Preserve the mandatory first iteration and its side exits.
    FirstIterationGuaranteed =
        NonUndef && isGuaranteedNotToBePoison(EntryIV, nullptr, Point, &DT) &&
        isGuaranteedNotToBePoison(EntryLimit, nullptr, Point, &DT);
  }

  return StripMineShape{Preheader,   Header,      Latch,
                        ExitingBB,   ExitBB,      Br,
                        LatchIV,     ExitSuccIdx, LimitIdx,
                        Increasing,  Inclusive,   FirstIterationGuaranteed,
                        ContinuePred};
}

// Back-edge polls owned by L (not a sub-loop) whose block dominates the latch:
// these fire on every iteration that reaches the back-edge, so they are the
// relocation candidates for strip mining. (The back-edge poll may sit in a
// header/body block that dominates the latch, not only in the latch itself.)
// Dominance proves coverage only; relocation's separate memory and deopt-state
// gates below do the real work; the loop-tree poll-deletion pass owns polls
// that are not on the back-edge path (early-return, conditional).
SmallVector<CallInst *, 4> collectBackEdgePolls(Loop *L, LoopInfo &LI,
                                                DominatorTree &DT) {
  BasicBlock *Latch = L->getLoopLatch();
  SmallVector<CallInst *, 4> Out;
  for (BasicBlock *BB : L->blocks()) {
    if (LI.getLoopFor(BB) != L)
      continue;
    if (!DT.dominates(BB, Latch))
      continue;
    for (Instruction &I : *BB)
      if (isSafepointPoll(I))
        Out.push_back(cast<CallInst>(&I));
  }
  return Out;
}

CallInst *findRelocationCandidate(Loop *L, LoopInfo &LI, DominatorTree &DT) {
  BasicBlock *Latch = L->getLoopLatch();
  for (BasicBlock *BB = Latch; BB && L->contains(BB);) {
    if (LI.getLoopFor(BB) == L)
      for (Instruction &I : llvm::reverse(*BB))
        if (isSafepointPoll(I))
          return cast<CallInst>(&I);

    DomTreeNode *Node = DT.getNode(BB);
    DomTreeNode *IDom = Node ? Node->getIDom() : nullptr;
    BB = IDom ? IDom->getBlock() : nullptr;
  }
  return nullptr;
}

struct HeaderPhiState {
  PHINode *Phi;
  Value *PreheaderValue;
  Value *LatchValue;
};

enum class PrimaryExitValueKind {
  LoopInvariant,
  ResumeIV,
  TruncatedResumeIV,
  LiftedRecurrence,
};

struct PrimaryExitPhiState {
  PHINode *Phi;
  Value *IncomingValue;
  PrimaryExitValueKind Kind;
  unsigned RecurrenceIndex;
};

struct InclusiveRuntimeGuard {
  ICmpInst::Predicate Predicate;
  ICmpInst::Predicate FirstIterationPredicate;
  APInt Bound;
  jeandle::SafepointClonePlan Clone;
};

// Check the primary exit only. Side exits retain their original control and
// state. The function is reducible, so cutting backedges leaves a DAG. Stay
// outside sibling loops whose polls may be moved by another plan.
static std::optional<SmallVector<CallInst *, 2>>
findExitCoverage(Loop &L, BasicBlock *Exit, jeandle::SafepointLoopAnalysis &A) {
  SmallVector<CallInst *, 2> ParentPolls;
  SmallVector<BasicBlock *, 4> Pending{Exit};
  SmallPtrSet<BasicBlock *, 8> Visited;
  while (!Pending.empty()) {
    BasicBlock *BB = Pending.pop_back_val();
    if (!Visited.insert(BB).second)
      continue;
    Loop *Owner = A.LI.getLoopFor(BB);
    if (!A.Work.spend(BB->size() + succ_size(BB) + 1) || BB->isEHPad() ||
        (Owner && (Owner == &L || !Owner->contains(&L))))
      return std::nullopt;
    bool Covered = false;
    for (Instruction &I : *BB) {
      if (isa<InvokeInst>(I))
        return std::nullopt;
      if (jeandle::isSafepoint(I)) {
        // Parent coverage can be satisfied by an earlier call that does
        // not serve this exit. Protect the exact poll we depend on.
        if (Owner && isSafepointPoll(I))
          ParentPolls.push_back(cast<CallInst>(&I));
        Covered = true;
        break;
      }
      if (I.mayReadOrWriteMemory() || I.mayHaveSideEffects() ||
          !isGuaranteedToTransferExecutionToSuccessor(&I))
        return std::nullopt;
    }
    if (Covered)
      continue;
    if (!isa<BranchInst>(BB->getTerminator()))
      return std::nullopt;
    for (BasicBlock *Succ : successors(BB)) {
      if (A.DT.dominates(Succ, BB))
        return std::nullopt;
      Pending.push_back(Succ);
    }
  }
  return ParentPolls;
}

struct StripMinePlan {
  Loop *L;
  StripMineShape Shape;
  PHINode *IVPhi;
  ICmpInst *ExitCmp;
  CallInst *PollToMove;
  SmallVector<CallInst *, 4> AllPolls;
  SmallVector<PHINode *, 4> LiftedHeaderPhis;
  SmallVector<HeaderPhiState, 4> HeaderPhis;
  SmallVector<PrimaryExitPhiState, 4> PrimaryExitPhis;
  std::optional<InclusiveRuntimeGuard> RuntimeGuard;
  APInt AbsStepN;
  bool IsSigned;
  uint64_t ChunkIters;
  Value *InitVal;
  Value *Limit;
  // If present, the final batch reaches a service point on every path.
  std::optional<SmallVector<CallInst *, 2>> ExitCoverage = std::nullopt;

  bool preTestOuter() const {
    return Shape.FirstIterationGuaranteed && !ExitCoverage;
  }

  // Check the complete structural contract before applying the plan.
  bool stillStructurallyValid(LoopInfo &LI, DominatorTree &DT) const;
};

bool isSafeToVersionInclusiveLoop(Loop *L) {
  if (!L->isSafeToClone())
    return false;

  SmallVector<BasicBlock *, 4> ExitBlocks;
  L->getUniqueExitBlocks(ExitBlocks);
  for (BasicBlock *ExitBB : ExitBlocks) {
    auto It = ExitBB->getFirstNonPHIIt();
    if (It != ExitBB->end() && It->isEHPad())
      return false;
  }

  for (BasicBlock *BB : L->blocks()) {
    for (Instruction &I : *BB) {
      if (I.getType()->isTokenTy() && I.isUsedOutsideOfBlock(BB))
        return false;
      auto *CB = dyn_cast<CallBase>(&I);
      if (!CB)
        continue;
      if (isa<InvokeInst>(CB) || CB->isConvergent() ||
          CB->getAttributes()
              .getFnAttr(jeandle::Attribute::StatepointID)
              .isValid())
        return false;
    }
  }
  return true;
}

// A runtime guard can establish arithmetic safety only. Check the poll and
// exit state before cloning a long loop whose only benefit is batching.
struct BatchBoundary {
  CallInst *PollToMove;
  SmallVector<CallInst *, 4> Polls;
  SmallVector<PHINode *, 4> LiftedHeaderPhis;
  SmallVector<PrimaryExitPhiState, 4> PrimaryExitPhis;
};

std::optional<BatchBoundary>
planBatchBoundary(Loop *L, const IVInfo &IV, const StripMineShape &Shape,
                  ICmpInst *ExitCmp, FunctionAnalysisManager &AM,
                  jeandle::SafepointLoopAnalysis &A) {
  // The original comparison must stay available to any other users.
  if (!ExitCmp->hasOneUse())
    return std::nullopt;
  LoopInfo &LI = A.LI;
  DominatorTree &DT = A.DT;
  SmallVector<CallInst *, 4> Polls = collectBackEdgePolls(L, LI, DT);
  if (Polls.empty()) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": no backedge poll\n");
    return std::nullopt;
  }
  jeandle::AncestorPollRequirements AncestorRequirements =
      jeandle::computeAncestorPollRequirements(*L, A);
  for (CallInst *P : Polls)
    if (AncestorRequirements.isRequired(*P, DT)) {
      LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                        << ": backedge poll required by an ancestor loop\n");
      return std::nullopt;
    }

  // Select the poll closest to the latch on the dominator chain, and the last
  // poll in that block. This is independent of Loop::blocks() traversal order
  // and matches the keep-one policy used by poll elimination.
  CallInst *PollToMove = findRelocationCandidate(L, LI, DT);
  if (!PollToMove) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": no relocation candidate poll\n");
    return std::nullopt;
  }

  auto &MSSA =
      AM.getResult<MemorySSAAnalysis>(*Shape.Header->getParent()).getMSSA();
  if (!jeandle::canRelocateSafepointPoll(*PollToMove, *L, MSSA)) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": poll is not a movable backedge state\n");
    return std::nullopt;
  }
  if (!PollToMove->arg_empty())
    return std::nullopt;
  for (unsigned I = 0; I != PollToMove->getNumOperandBundles(); ++I)
    for (const Use &U : PollToMove->getOperandBundleAt(I).Inputs)
      if (U->getType()->isTokenTy())
        return std::nullopt;

  // Every non-IV header phi is a recurrence that must continue across batches,
  // so all of them are threaded through the outer loop — not only those that
  // leak out via an exit phi.
  SmallVector<PHINode *, 4> LiftedHeaderPhis;
  DenseMap<Value *, unsigned> Recurrences;
  for (PHINode &Phi : Shape.Header->phis()) {
    if (&Phi == IV.Phi)
      continue;
    Recurrences.try_emplace(Phi.getIncomingValueForBlock(Shape.Latch),
                            LiftedHeaderPhis.size());
    LiftedHeaderPhis.push_back(&Phi);
  }

  // Pre-mutation validation: every value leaking out through an exit LCSSA phi
  // must be representable at the selected outer-loop exit. Record the exact
  // recurrence whose latch value supplies each non-invariant incoming; a value
  // can also be a different header phi in cyclic recurrences, so its SSA
  // identity alone does not preserve that role.
  SmallVector<PrimaryExitPhiState, 4> PrimaryExitPhis;
  for (PHINode &Phi : Shape.ExitBB->phis()) {
    if (!A.Work.spend(Phi.getNumIncomingValues()))
      return std::nullopt;
    int Idx = Phi.getBasicBlockIndex(Shape.ExitingBB);
    if (Idx < 0)
      continue;
    Value *V = Phi.getIncomingValue(Idx);
    if (L->isLoopInvariant(V)) {
      PrimaryExitPhis.push_back(
          {&Phi, V, PrimaryExitValueKind::LoopInvariant, 0});
      continue;
    }
    if (V == Shape.ResumeIV) {
      PrimaryExitPhis.push_back({&Phi, V, PrimaryExitValueKind::ResumeIV, 0});
      continue;
    }
    if (auto *Trunc = dyn_cast<TruncInst>(V)) {
      if (Trunc->getOperand(0) == Shape.ResumeIV) {
        PrimaryExitPhis.push_back(
            {&Phi, V, PrimaryExitValueKind::TruncatedResumeIV, 0});
        continue;
      }
    }
    auto It = Recurrences.find(V);
    if (It == Recurrences.end()) {
      LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                        << ": unsupported exit phi\n");
      return std::nullopt;
    }
    PrimaryExitPhis.push_back(
        {&Phi, V, PrimaryExitValueKind::LiftedRecurrence, It->second});
  }

  return BatchBoundary{PollToMove, std::move(Polls),
                       std::move(LiftedHeaderPhis), std::move(PrimaryExitPhis)};
}

std::optional<StripMinePlan> buildStripMinePlanWithIV(
    Loop *L, const IVInfo &IV, ICmpInst *ExitCmp, FunctionAnalysisManager &AM,
    jeandle::SafepointLoopAnalysis &A, bool AllowRuntimeVersioning, uint64_t N,
    unsigned CloneBudget) {
  auto &SE = A.SE;
  auto &DT = A.DT;
  auto MaybeShape = checkStripMineShape(L, IV, ExitCmp, SE, DT);
  if (!MaybeShape) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": unsupported loop shape\n");
    return std::nullopt;
  }
  StripMineShape Shape = *MaybeShape;
  auto Boundary = planBatchBoundary(L, IV, Shape, ExitCmp, AM, A);
  if (!Boundary)
    return std::nullopt;

  if (N < 2) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": chunk budget below 2\n");
    return std::nullopt;
  }

  Type *Ty = IV.Phi->getType();
  Value *InitVal = IV.Phi->getIncomingValueForBlock(Shape.Preheader);
  Value *Limit = ExitCmp->getOperand(Shape.LimitOperandIdx);

  // Per-batch stride = |step| * Steps, where an inclusive predicate runs one
  // extra iteration so it advances Steps = N-1 (strict advances N). Compute it
  // in a wide value and bail unless it fits the IV type as a positive bound:
  // a narrow IV (or a chunk budget too large for the type) would otherwise
  // overflow the clamp arithmetic — truncating to a smaller or zero stride and,
  // at stride zero, spinning the outer loop forever. Bailing keeps such loops
  // un-mined (they retain their poll) rather than miscompiled.
  unsigned BitWidth = Ty->getIntegerBitWidth();
  uint64_t Steps = Shape.Inclusive ? N - 1 : N;
  bool IsSigned = ICmpInst::isSigned(Shape.ContinuePredicate);
  APInt WideStride =
      IV.Step.abs().zext(BitWidth + StripMineStrideOverflowWidenBits) *
      APInt(BitWidth + StripMineStrideOverflowWidenBits, Steps,
            /*isSigned=*/false);
  if (WideStride.isZero() ||
      WideStride.getActiveBits() + (IsSigned ? 1 : 0) > BitWidth) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": batch stride overflows IV type\n");
    return std::nullopt;
  }
  APInt AbsStepN = WideStride.trunc(BitWidth);

  // The IV must not wrap inside a poll-free batch. A pre-tested outer may use
  // facts established at loop entry; a post-tested outer executes its first
  // batch unconditionally and therefore requires recurrence-level no-wrap.
  const SCEV *LimitS = SE.getSCEV(Limit);
  const Instruction *LoopEntryCtx = Shape.Header->getTerminator();
  bool HasRecurrenceNoWrap =
      IsSigned ? IV.AR->hasNoSignedWrap()
               : Shape.Increasing && IV.AR->hasNoUnsignedWrap();
  std::optional<InclusiveRuntimeGuard> RuntimeGuard;
  if (!Shape.Inclusive) {
    bool HasStableInit = isGuaranteedNotToBeUndefOrPoison(InitVal);
    bool HasStableLimit = isGuaranteedNotToBeUndefOrPoison(Limit);
    bool HasValueIndependentNoWrap =
        HasRecurrenceNoWrap ||
        (Shape.FirstIterationGuaranteed && IV.Step.abs().isOne());
    // An entry guard over an undef-dependent value does not constrain a later
    // freeze of that value. Only accept unstable operands when no-wrap follows
    // from the step/recurrence itself; applyStripMinePlan then freezes each
    // operand once before duplicating it across the outer and inner tests.
    if ((!HasStableInit || !HasStableLimit) && !HasValueIndependentNoWrap) {
      LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                        << ": cannot prove exclusive no-wrap\n");
      return std::nullopt;
    }
    bool CanProveNoWrap =
        Shape.FirstIterationGuaranteed
            ? canProveExclusiveNoWrap(IV.AR, IV.Step, LimitS, LoopEntryCtx,
                                      IsSigned, Shape.Increasing, SE)
            : HasRecurrenceNoWrap;
    if (!CanProveNoWrap) {
      LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                        << ": cannot prove exclusive no-wrap\n");
      return std::nullopt;
    }
  } else {
    // The clamp and loop test use these operands separately. A SCEV range does
    // not make transitive uses of an undef-dependent SSA value agree.
    bool HasStableInit = isGuaranteedNotToBeUndefOrPoison(InitVal);
    bool HasStableLimit = isGuaranteedNotToBeUndefOrPoison(Limit);
    bool CanProveNoWrap = Shape.FirstIterationGuaranteed
                              ? canProveInclusiveNoWrap(
                                    IV.AR, IV.Step, Limit, LimitS, LoopEntryCtx,
                                    IsSigned, Shape.Increasing, SE)
                              : HasStableLimit && HasRecurrenceNoWrap;
    if (!HasStableInit || !CanProveNoWrap) {
      bool IsSupportedRuntimeShape =
          AllowRuntimeVersioning && IsSigned && !IV.Step.isMinSignedValue() &&
          IV.Phi->getType()->isIntegerTy(32) &&
          !Shape.Latch->getTerminator()->getMetadata(InclusiveSlowPathMD);
      if (!IsSupportedRuntimeShape) {
        LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                          << ": inclusive loop not versionable\n");
        return std::nullopt;
      }

      auto Clone = jeandle::planSafepointClone(*L, CloneBudget, A.Work);
      if (!Clone || !isSafeToVersionInclusiveLoop(L))
        return std::nullopt;

      APInt GuardBound = Shape.Increasing
                             ? APInt::getSignedMaxValue(/*numBits=*/32)
                             : APInt::getSignedMinValue(/*numBits=*/32);
      if (Shape.Increasing) {
        GuardBound -= IV.Step;
        GuardBound += 1;
      } else {
        GuardBound += IV.Step.abs();
        GuardBound -= 1;
      }
      RuntimeGuard = InclusiveRuntimeGuard{
          Shape.Increasing ? ICmpInst::ICMP_SLT : ICmpInst::ICMP_SGT,
          Shape.Increasing ? ICmpInst::ICMP_SLE : ICmpInst::ICMP_SGE,
          GuardBound, std::move(*Clone)};
    }
  }

  // Header AddRec flags constrain values that reach the next header. A
  // side-exiting iteration can still execute a wrapping update and expose it
  // before leaving the loop. Establish the instruction's range separately.
  auto *Update = dyn_cast<BinaryOperator>(Shape.ResumeIV);
  if (!RuntimeGuard) {
    bool SafeUpdate =
        Update && (IsSigned ? Update->hasNoSignedWrap()
                            : Shape.Increasing && Update->hasNoUnsignedWrap());
    if (!SafeUpdate && Update) {
      unsigned BW = IV.Step.getBitWidth();
      APInt Bound = Shape.Increasing ? (IsSigned ? APInt::getSignedMaxValue(BW)
                                                 : APInt::getMaxValue(BW)) -
                                           IV.Step
                                     : (IsSigned ? APInt::getSignedMinValue(BW)
                                                 : APInt::getMinValue(BW)) +
                                           IV.Step.abs();
      auto Pred = Shape.Increasing
                      ? (IsSigned ? ICmpInst::ICMP_SLE : ICmpInst::ICMP_ULE)
                      : (IsSigned ? ICmpInst::ICMP_SGE : ICmpInst::ICMP_UGE);
      SafeUpdate = SE.isKnownPredicateAt(Pred, SE.getSCEV(IV.Phi),
                                         SE.getConstant(Bound), Update);
      // Induction over executed updates: the first operand is safe, and
      // every later header value satisfied the source continuation test.
      // This also covers the final update even when a side exit follows it.
      if (!SafeUpdate) {
        APInt LimitBound = Bound;
        if (!Shape.Inclusive)
          LimitBound += Shape.Increasing ? 1 : -1;
        bool SafeLimit = SE.isKnownPredicateAt(
            Pred, LimitS, SE.getConstant(LimitBound), Update);
        bool SafeStart = SE.isKnownPredicateAt(
            Pred, SE.getSCEV(InitVal), SE.getConstant(Bound),
            Shape.Preheader->getTerminator());
        if (!SafeStart && Shape.FirstIterationGuaranteed)
          SafeStart = SafeLimit;
        SafeUpdate = SafeStart && SafeLimit;
      }
    }
    if (!SafeUpdate) {
      LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                        << ": source update may wrap on a side exit\n");
      return std::nullopt;
    }
  }

  SmallVector<HeaderPhiState, 4> HeaderPhis;
  for (PHINode &Phi : Shape.Header->phis())
    HeaderPhis.push_back({&Phi, Phi.getIncomingValueForBlock(Shape.Preheader),
                          Phi.getIncomingValueForBlock(Shape.Latch)});

  return StripMinePlan{L,
                       Shape,
                       IV.Phi,
                       ExitCmp,
                       Boundary->PollToMove,
                       std::move(Boundary->Polls),
                       std::move(Boundary->LiftedHeaderPhis),
                       std::move(HeaderPhis),
                       std::move(Boundary->PrimaryExitPhis),
                       std::move(RuntimeGuard),
                       AbsStepN,
                       IsSigned,
                       N,
                       InitVal,
                       Limit};
}

std::optional<StripMinePlan>
buildStripMinePlan(Loop *L, FunctionAnalysisManager &AM,
                   jeandle::SafepointLoopAnalysis &A,
                   SafepointStripMiningMode Mode, unsigned CloneBudget) {
  auto &SE = A.SE;
  auto &DT = A.DT;
  if (!L->isInnermost()) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": not innermost\n");
    return std::nullopt;
  }
  ICmpInst *Cmp = L->getLatchCmpInst();
  if (!Cmp || !isAcceptablePredicate(Cmp->getPredicate())) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": no supported latch compare\n");
    return std::nullopt;
  }
  bool LongCounted = Mode == SafepointStripMiningMode::LongCountedLoop;
  bool AllowRuntimeVersioning =
      Mode == SafepointStripMiningMode::InclusiveLoopVersioning;
  if (LongCounted && !Cmp->getOperand(0)->getType()->isIntegerTy(64))
    return std::nullopt;
  if (AllowRuntimeVersioning) {
    auto *Br = cast<BranchInst>(L->getLoopLatch()->getTerminator());
    auto Continue = Br->getSuccessor(0) == L->getHeader()
                        ? Cmp->getPredicate()
                        : Cmp->getInversePredicate();
    if (Cmp->isEquality() || !CmpInst::isTrueWhenEqual(Continue))
      return std::nullopt;
  }
  // A loop whose symbolic maximum backedge count is below the shared budget
  // already meets the short-loop policy and needs no outer loop.
  if (LongCounted ? A.isExempt(*L) : jeandle::loopWithinPollBudget(*L, SE)) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": within budget (short loop)\n");
    return std::nullopt;
  }
  if (!L->isLCSSAForm(DT) || !L->getLoopLatch() ||
      L->getLoopLatch()->getTerminator()->getMetadata(InclusiveSlowPathMD)) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": not in LCSSA/simplify form or slow-path clone\n");
    return std::nullopt;
  }

  // A loop that reaches a guaranteed-safepoint call on every iteration needs
  // no outer loop: C2 declines to strip-mine loops with calls
  // (is_counted_loop's !loop->_has_call) and just drops the back-edge poll.
  // Skip the wrap here and let the following deletion pass erase the poll as
  // call-covered.
  if (A.hasCoverage(*L, true)) {
    LLVM_DEBUG(
        dbgs() << "  reject " << L->getHeader()->getName()
               << ": loop already reaches a guaranteed-safepoint call\n");
    return std::nullopt;
  }

  auto IV = findIntInduction(L, Cmp, SE);
  if (!IV) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": no canonical integer induction\n");
    return std::nullopt;
  }
  if (LongCounted && Cmp->isUnsigned() && !Cmp->hasSameSign() &&
      !(SE.isKnownNonNegative(SE.getSCEV(Cmp->getOperand(0))) &&
        SE.isKnownNonNegative(SE.getSCEV(Cmp->getOperand(1)))))
    return std::nullopt;
  // With periodic polling disabled, only long loops without an independent
  // bound reach this path. Use Graal's long-loop strip size, subject to the
  // tighter int-span limit for large strides.
  constexpr uint64_t LongBatch = 4096;
  uint64_t N = jeandle::getLoopStripMiningIter();
  if (LongCounted)
    N = std::min(LongBatch, jeandle::getLongCountedLoopIterations(IV->Step));
  auto Plan = buildStripMinePlanWithIV(L, *IV, Cmp, AM, A,
                                       AllowRuntimeVersioning, N, CloneBudget);
  if (Plan && AllowRuntimeVersioning && !Plan->RuntimeGuard) {
    LLVM_DEBUG(dbgs() << "  reject " << L->getHeader()->getName()
                      << ": versioning declined (provably no-wrap)\n");
    return std::nullopt;
  }
  return Plan;
}

bool StripMinePlan::stillStructurallyValid(LoopInfo &LI,
                                           DominatorTree &DT) const {
  if (!L->isInnermost() || L->getHeader() != Shape.Header ||
      L->getLoopPreheader() != Shape.Preheader ||
      L->getLoopLatch() != Shape.Latch || LI.getLoopFor(Shape.Header) != L ||
      !L->contains(Shape.ExitingBB) || !L->isLCSSAForm(DT))
    return false;
  // The surgery reroutes the preheader's plain branch to the header; it must
  // still be one (the shape check required it at plan time).
  auto *PreheaderBr = dyn_cast<BranchInst>(Shape.Preheader->getTerminator());
  if (!PreheaderBr || PreheaderBr->getNumSuccessors() != 1 ||
      PreheaderBr->getSuccessor(0) != Shape.Header)
    return false;
  if (!jeandle::isSafepointPoll(*PollToMove) || !PollToMove->getParent() ||
      LI.getLoopFor(PollToMove->getParent()) != L ||
      !DT.dominates(PollToMove->getParent(), Shape.Latch))
    return false;
  if (ExitCmp->getParent() != Shape.ExitingBB || !ExitCmp->hasOneUse() ||
      ExitCmp->getOperand(Shape.LimitOperandIdx) != Limit ||
      !DT.dominates(Limit, PreheaderBr) ||
      ExitCmp->getOperand(1 - Shape.LimitOperandIdx) != Shape.ResumeIV ||
      Shape.ExitingBr->getParent() != Shape.ExitingBB ||
      Shape.ExitingBr->getCondition() != ExitCmp ||
      Shape.ExitingBr->getSuccessor(Shape.ExitSuccessorIdx) != Shape.ExitBB)
    return false;
  for (CallInst *P : AllPolls)
    if (!jeandle::isSafepointPoll(*P) || !P->getParent() ||
        LI.getLoopFor(P->getParent()) != L)
      return false;
  for (const HeaderPhiState &State : HeaderPhis) {
    int PreheaderIdx = State.Phi->getBasicBlockIndex(Shape.Preheader);
    int LatchIdx = State.Phi->getBasicBlockIndex(Shape.Latch);
    if (PreheaderIdx < 0 || LatchIdx < 0 ||
        State.Phi->getIncomingValue(PreheaderIdx) != State.PreheaderValue ||
        State.Phi->getIncomingValue(LatchIdx) != State.LatchValue)
      return false;
  }
  for (const PrimaryExitPhiState &State : PrimaryExitPhis) {
    int Idx = State.Phi->getBasicBlockIndex(Shape.ExitingBB);
    if (Idx < 0 || State.Phi->getIncomingValue(Idx) != State.IncomingValue)
      return false;
    switch (State.Kind) {
    case PrimaryExitValueKind::LoopInvariant:
      if (!L->isLoopInvariant(State.IncomingValue))
        return false;
      break;
    case PrimaryExitValueKind::ResumeIV:
      if (State.IncomingValue != Shape.ResumeIV)
        return false;
      break;
    case PrimaryExitValueKind::TruncatedResumeIV: {
      auto *Trunc = dyn_cast<TruncInst>(State.IncomingValue);
      if (!Trunc || Trunc->getOperand(0) != Shape.ResumeIV)
        return false;
      break;
    }
    case PrimaryExitValueKind::LiftedRecurrence:
      if (State.RecurrenceIndex >= LiftedHeaderPhis.size() ||
          LiftedHeaderPhis[State.RecurrenceIndex]->getIncomingValueForBlock(
              Shape.Latch) != State.IncomingValue)
        return false;
      break;
    }
  }
  if (RuntimeGuard) {
    if (!isSafeToVersionInclusiveLoop(L) || !L->hasDedicatedExits())
      return false;
    for (const auto &Incoming : RuntimeGuard->Clone.ExitPhiIncomings) {
      int Idx = Incoming.Phi->getBasicBlockIndex(Incoming.ExitingBB);
      if (Idx < 0 ||
          Incoming.Phi->getIncomingValue(Idx) != Incoming.IncomingValue)
        return false;
    }
  }
  return true;
}

void replaceLoopUses(Loop *L, Value *From, Value *To) {
  if (From == To)
    return;
  if (isa<Constant>(From)) {
    // Constants have no use list to filter: rewrite in-loop uses directly.
    // Freezing undef/poison unifies every use to one frozen value — a valid
    // refinement that keeps all duplicated uses in agreement.
    for (BasicBlock *BB : L->blocks())
      for (Instruction &I : *BB)
        I.replaceUsesOfWith(From, To);
    return;
  }
  From->replaceUsesWithIf(To, [L](Use &U) {
    auto *I = dyn_cast<Instruction>(U.getUser());
    return I && L->contains(I);
  });
}

struct FrozenOperands {
  Value *StableInit = nullptr;
  Value *StableLimit = nullptr;
};

// Freeze InitVal/Limit when either may be undef/poison so the duplicated tests
// in the outer-loop (strip mining) or the cloned slow path (inclusive
// versioning) agree on a single stable value. Operands already known non-undef
// are returned unchanged. `B` must be positioned where the freeze should
// materialize (the preheader terminator for strip mining, the versioning check
// block for inclusive versioning); `Prefix` selects the freeze value names
// ("exclusive.*" / "inclusive.*"). In-loop uses of a frozen operand are
// rewritten to the frozen value. Shared by applyStripMinePlan and
// versionLoopWithLimitGuard.
static FrozenOperands freezeLoopOperands(Loop *L, Value *InitVal, Value *Limit,
                                         IRBuilder<> &B, StringRef Prefix) {
  Value *StableLimit = isGuaranteedNotToBeUndefOrPoison(Limit)
                           ? Limit
                           : B.CreateFreeze(Limit, Prefix + ".limit.fr");
  Value *StableInit =
      InitVal == Limit ? StableLimit
                       : (isGuaranteedNotToBeUndefOrPoison(InitVal)
                              ? InitVal
                              : B.CreateFreeze(InitVal, Prefix + ".start.fr"));
  replaceLoopUses(L, Limit, StableLimit);
  replaceLoopUses(L, InitVal, StableInit);
  return {StableInit, StableLimit};
}

void versionLoopWithLimitGuard(Loop *FastLoop, const StripMineShape &Shape,
                               Value *Init, Value *Limit,
                               const InclusiveRuntimeGuard &Guard,
                               StringRef Prefix, LoopInfo &LI,
                               DominatorTree &DT, AssumptionCache &AC) {
  Function *F = Shape.Header->getParent();

  BasicBlock *CheckBB = Shape.Preheader;
  BasicBlock *FastPreheader =
      SplitBlock(CheckBB, CheckBB->getTerminator(), &DT, &LI, nullptr,
                 Shape.Header->getName() + "." + Prefix + ".fast.ph");

  IRBuilder<> CheckBuilder(CheckBB->getTerminator());
  // Freeze only operands that may be undef/poison; stable operands (constants,
  // noundef values) are read directly by the guard and the duplicated tests.
  auto [StableInit, StableLimit] =
      freezeLoopOperands(FastLoop, Init, Limit, CheckBuilder, Prefix);

  ValueToValueMapTy VMap;
  SmallVector<BasicBlock *, 8> SlowBlocks;
  Loop *SlowLoop =
      cloneLoopWithPreheader(FastPreheader, CheckBB, FastLoop, VMap,
                             "." + Prefix + ".slow", &LI, &DT, SlowBlocks);
  remapInstructionsInBlocks(SlowBlocks, VMap);
  finalizeClonedLoop(SlowBlocks, "slow", AC);

  auto *SlowPreheader = cast<BasicBlock>(VMap[FastPreheader]);
  for (const auto &Incoming : Guard.Clone.ExitPhiIncomings) {
    auto *SlowExitingBB = cast<BasicBlock>(VMap[Incoming.ExitingBB]);
    Value *SlowValue = Incoming.IncomingValue;
    if (auto It = VMap.find(SlowValue); It != VMap.end())
      SlowValue = It->second;
    Incoming.Phi->addIncoming(SlowValue, SlowExitingBB);
  }

  Instruction *OldTerm = CheckBB->getTerminator();
  BasicBlock *NoWrapCheckBB = BasicBlock::Create(F->getContext(),
                                                 Shape.Header->getName() + "." +
                                                     Prefix + ".no_wrap.check",
                                                 F, SlowPreheader);
  if (Loop *ParentL = FastLoop->getParentLoop())
    ParentL->addBasicBlockToLoop(NoWrapCheckBB, LI);
  IRBuilder<> B(NoWrapCheckBB);
  Value *NoWrap =
      B.CreateICmp(Guard.Predicate, StableLimit,
                   ConstantInt::get(StableLimit->getType(), Guard.Bound),
                   Prefix + ".no_wrap");
  B.CreateCondBr(NoWrap, FastPreheader, SlowPreheader);

  IRBuilder<> EntryBuilder(OldTerm);
  Value *FirstIteration =
      EntryBuilder.CreateICmp(Guard.FirstIterationPredicate, StableInit,
                              StableLimit, Prefix + ".first_iteration");
  EntryBuilder.CreateCondBr(FirstIteration, NoWrapCheckBB, SlowPreheader);
  OldTerm->eraseFromParent();

  SlowLoop->getLoopLatch()->getTerminator()->setMetadata(
      InclusiveSlowPathMD, MDNode::get(F->getContext(), {}));

  // The slow preheader is still immediately dominated by CheckBB. The
  // fast path now goes through the no-wrap check. Inside each version the
  // dominators are unchanged. Connect the cloned exits before splitting them.
  DT.addNewBlock(NoWrapCheckBB, CheckBB);
  DT.changeImmediateDominator(FastPreheader, NoWrapCheckBB);
  SmallVector<DominatorTree::UpdateType, 4> Updates;
  for (BasicBlock *From : SlowLoop->blocks()) {
    // A switch can have several edges to the same destination.
    SmallPtrSet<BasicBlock *, 4> Seen;
    for (BasicBlock *To : successors(From))
      if (!SlowLoop->contains(To) && Seen.insert(To).second)
        Updates.emplace_back(DominatorTree::Insert, From, To);
  }
  DT.applyUpdates(Updates);
  formDedicatedExitBlocks(SlowLoop, &DT, &LI, nullptr, true);
  formDedicatedExitBlocks(FastLoop, &DT, &LI, nullptr, true);

  LLVM_DEBUG(dbgs() << "  " << Prefix << ": versioned "
                    << Shape.Header->getName()
                    << " (cloned slow path behind no-wrap guard)\n");
}

// Test the latch limit before dropping an int backedge poll, batching a
// long induction, or batching an int loop of a wider step. The clone keeps
// the wrapping Java induction and every original deopt state.
struct LoopLimitPlan {
  Loop *L;
  StripMineShape Shape;
  Value *Init;
  Value *Limit;
  InclusiveRuntimeGuard Guard;
};

std::optional<LoopLimitPlan> planLoopLimit(Loop &L,
                                           jeandle::SafepointLoopAnalysis &A,
                                           FunctionAnalysisManager &AM,
                                           unsigned CloneBudget) {
  if (!L.isInnermost() || !L.isLoopSimplifyForm() || !L.isLCSSAForm(A.DT) ||
      L.getLoopLatch()->getTerminator()->getMetadata(InclusiveSlowPathMD))
    return std::nullopt;
  auto *Cmp = L.getLatchCmpInst();
  if (!Cmp || !Cmp->getOperand(0)->getType()->isIntegerTy())
    return std::nullopt;
  unsigned Width = Cmp->getOperand(0)->getType()->getIntegerBitWidth();
  // A unit-step != reaches its target without signed wrap on the ordered
  // path. Keep the original modular test and its poll on the other path.
  bool GuardNE = Width == 32 && Cmp->isEquality();
  if ((!Cmp->isSigned() && !GuardNE) || (Width != 32 && Width != 64))
    return std::nullopt;
  auto IV = findIntInduction(&L, Cmp, A.SE,
                             /*AllowBoundedStep=*/Width == 32 && !GuardNE);
  if (!IV || (Width == 64 ? !jeandle::getLongCountedLoopIterations(IV->Step)
                          : IV->Step.abs().ugt(INT32_MAX / 2)))
    return std::nullopt;
  auto Shape = checkStripMineShape(&L, *IV, Cmp, A.SE, A.DT, GuardNE);
  if (!Shape || (!GuardNE && !Shape->Inclusive && IV->Step.abs().isOne()))
    return std::nullopt;
  auto *Update = cast<BinaryOperator>(Shape->ResumeIV);
  // With periodic polling the miner's inclusive versioning owns inclusive
  // loops, and the induction miner needs no guard for a unit step or a loop
  // tested with "!=": it turns a unit-step "!=" test into a signed test, for
  // either counter width. A wider "!=" step and a runtime stride stay with
  // the budget miner, which needs no guard. A long counter is not versioned
  // either: the induction miner proves the last update of a loop in range
  // when its limit fits the int range, and leaves one with a limit of unknown
  // range to the budget miner. Only an int loop of a wider constant step is
  // versioned.
  bool ConstantStep = isa<ConstantInt>(
      Update->getOperand(IV->Phi == Update->getOperand(0) ? 1 : 0));
  if (jeandle::getLoopStripMiningIter() != 0 &&
      (Width != 32 || GuardNE || Shape->Inclusive || IV->Step.abs().isOne() ||
       !ConstantStep))
    return std::nullopt;
  Value *Limit = Cmp->getOperand(Shape->LimitOperandIdx);
  if (Update->hasNoSignedWrap() || !L.isLoopInvariant(Limit) ||
      (Width == 32 && collectBackEdgePolls(&L, A.LI, A.DT).empty()) ||
      A.isExempt(L) || A.hasCoverage(L, /*CallsOnly=*/true) ||
      A.Work.exhausted())
    return std::nullopt;

  // In an inclusive loop, the limit itself may be incremented. An exclusive
  // comparison leaves one extra unit of headroom. The entry-order guard
  // extends the same bound to the mandatory first iteration after rotation.
  auto Pred = Shape->Increasing ? ICmpInst::ICMP_SLE : ICmpInst::ICMP_SGE;
  APInt Bound = Shape->Increasing ? APInt::getSignedMaxValue(Width) - IV->Step
                                  : APInt::getSignedMinValue(Width) - IV->Step;
  if (!Shape->Inclusive)
    Bound += Shape->Increasing ? 1 : -1;
  auto *PreheaderTerm = Shape->Preheader->getTerminator();
  const SCEV *LimitS = A.SE.getSCEV(Limit);
  const SCEV *BoundS = A.SE.getConstant(Bound);
  if ((Shape->FirstIterationGuaranteed &&
       A.SE.isKnownPredicateAt(Pred, LimitS, BoundS, PreheaderTerm)) ||
      A.SE.isKnownPredicateAt(ICmpInst::getInversePredicate(Pred), LimitS,
                              BoundS, PreheaderTerm) ||
      A.SE.isKnownPredicateAt(
          ICmpInst::getInversePredicate(Shape->ContinuePredicate),
          IV->AR->getStart(), LimitS, PreheaderTerm))
    return std::nullopt;

  auto Clone = jeandle::planSafepointClone(L, CloneBudget, A.Work);
  if (!Clone || !isSafeToVersionInclusiveLoop(&L))
    return std::nullopt;
  if (Width == 64 && !planBatchBoundary(&L, *IV, *Shape, Cmp, AM, A))
    return std::nullopt;

  Value *Init = IV->Phi->getIncomingValueForBlock(Shape->Preheader);
  InclusiveRuntimeGuard Guard{Pred, Shape->ContinuePredicate, std::move(Bound),
                              std::move(*Clone)};
  return LoopLimitPlan{&L, *Shape, Init, Limit, std::move(Guard)};
}

// Per-batch inner limit for a SIGNED counted loop, built as a C2-style
// residual-distance chunk in a 2*BW wide type:
//   Diff  = (Increasing ? Limit : OuterIV) - (Increasing ? OuterIV : Limit)
//   Chunk = trunc(smin(smax(Diff, 0), zext(StepN)))
//   Limit = OuterIV + Chunk (increasing) / OuterIV - Chunk (decreasing)
//
// This replaces sadd_sat/ssub_sat: ScalarEvolution does not model the signed
// saturating intrinsics (createSCEV falls through to getUnknown for them), so
// the old clamp left the inner loop's backedge-taken count as
// SCEVCouldNotCompute — defeating the unroll/vectorize that strip mining exists
// to enable. Every operation used here (sext, nsw sub, smax, smin, zext, trunc,
// nsw add/sub) is modeled by ScalarEvolution, so the inner trip count stays
// analyzable downstream.
//
// Widening the subtraction to 2*BW makes it overflow-free for any IV range:
// the difference of two BW-bit signed values always fits in 2*BW bits. That
// preserves the saturating-add behavior of never degenerating strip mining on
// extreme IV ranges (no perf cliff). chunk <= max(0, Diff) then bounds the
// IV-type add/sub to [OuterIV, Limit], so it is non-overflowing and safely
// carries nsw. NUW is intentionally not set: signed IV values may be negative.
static Value *emitSignedInnerLimit(IRBuilder<> &B, Value *OuterIV, Value *Limit,
                                   const APInt &AbsStepN, bool Increasing) {
  Type *IVTy = OuterIV->getType();
  unsigned BW = IVTy->getIntegerBitWidth();
  IntegerType *WideTy = IntegerType::get(B.getContext(), 2 * BW);

  Value *StepN = ConstantInt::get(IVTy, AbsStepN);
  Value *WideIV = B.CreateSExt(OuterIV, WideTy, "outer.iv.wide");
  Value *WideLim = B.CreateSExt(Limit, WideTy, "outer.limit.wide");
  Value *Diff = Increasing
                    ? B.CreateNSWSub(WideLim, WideIV, "outer.batch.dist")
                    : B.CreateNSWSub(WideIV, WideLim, "outer.batch.dist");
  Value *ZeroW = ConstantInt::get(WideTy, 0);
  Value *Rem =
      B.CreateBinaryIntrinsic(Intrinsic::smax, Diff, ZeroW,
                              /*FMFSource=*/nullptr, "outer.batch.rem");
  Value *StepNW = B.CreateZExt(StepN, WideTy, "outer.batch.stepn.wide");
  Value *ChunkW =
      B.CreateBinaryIntrinsic(Intrinsic::smin, Rem, StepNW,
                              /*FMFSource=*/nullptr, "outer.batch.chunk.wide");
  Value *Chunk = B.CreateTrunc(ChunkW, IVTy, "outer.batch.chunk");
  return Increasing ? B.CreateNSWAdd(OuterIV, Chunk, "outer.inner.limit")
                    : B.CreateNSWSub(OuterIV, Chunk, "outer.inner.limit");
}

// Preserve exact source values at the batch boundary. Existing outer
// recurrence PHIs can be reused; any other in-loop operand is carried through
// its own LCSSA PHI instead of being recomputed or interpreted as a next value.
static void relocatePollToOuterLatch(StripMinePlan &Plan, Value *OuterIVNext,
                                     ArrayRef<PHINode *> OuterReducNext,
                                     BranchInst *OuterBr) {
  Loop *L = Plan.L;
  const StripMineShape &Shape = Plan.Shape;
  CallInst *PollToMove = Plan.PollToMove;
  ArrayRef<PHINode *> LiftedHeaderPhis = Plan.LiftedHeaderPhis;

  DenseMap<Value *, Value *> Remap;
  auto addRemap = [&](Value *LatchVal, Value *Outer) {
    if (!L->isLoopInvariant(LatchVal))
      Remap[LatchVal] = Outer;
  };
  addRemap(Plan.IVPhi->getIncomingValueForBlock(Shape.Latch), OuterIVNext);
  for (size_t I = 0; I < LiftedHeaderPhis.size(); ++I)
    addRemap(LiftedHeaderPhis[I]->getIncomingValueForBlock(Shape.Latch),
             OuterReducNext[I]);
  SmallVector<OperandBundleDef, 1> Bundles;
  for (unsigned I = 0; I != PollToMove->getNumOperandBundles(); ++I) {
    auto OB = PollToMove->getOperandBundleAt(I);
    SmallVector<Value *, 8> Args;
    for (const Use &U : OB.Inputs) {
      Value *Original = U.get();
      if (L->isLoopInvariant(Original)) {
        Args.push_back(Original);
        continue;
      }
      auto It = Remap.find(Original);
      if (It == Remap.end()) {
        // Carry the value from the last executed source iteration. The poll
        // dominates this exit, so its operand is available on this edge.
        auto *Boundary = PHINode::Create(Original->getType(), 1,
                                         Original->getName() + ".poll.state",
                                         OuterBr->getParent()->begin());
        Boundary->addIncoming(Original, Shape.ExitingBB);
        It = Remap.insert({Original, Boundary}).first;
      }
      Args.push_back(It->second);
    }
    Bundles.emplace_back(OB.getTagName().str(), Args);
  }
  // Keep the LCSSA state in the common boundary block. When the primary
  // exit is covered, only the edge starting another batch needs the poll.
  Instruction *InsertBefore = OuterBr;
  if (Plan.ExitCoverage) {
    BasicBlock *PollBB =
        SplitEdge(OuterBr->getParent(), OuterBr->getSuccessor(0), nullptr,
                  nullptr, nullptr, Shape.Header->getName() + ".outer.poll");
    InsertBefore = PollBB->getTerminator();
    for (CallInst *P : *Plan.ExitCoverage)
      P->addFnAttr(Attribute::get(P->getContext(),
                                  jeandle::Attribute::StripMinedExitPoll));
  }
  auto *RelocatedPoll =
      CallBase::Create(PollToMove, Bundles, InsertBefore->getIterator());
  RelocatedPoll->addFnAttr(Attribute::get(OuterBr->getContext(),
                                          jeandle::Attribute::StripMinedPoll));
}

// Rewrite the primary-exit LCSSA PHI incomings at the boundary where the
// selected outer skeleton exits. A pre-tested outer loop exposes its current
// recurrences at OuterHeader; a post-tested outer loop exposes the
// just-completed batch at OuterLatch. Use the recurrence role recorded by the
// plan: in a cyclic recurrence, the same SSA value can be both one header phi
// and another phi's latch value, but only the latter describes its value on
// this exit.
static void fixupPrimaryExitPhis(StripMinePlan &Plan, BasicBlock *OuterHeader,
                                 BasicBlock *OuterLatch, PHINode *OuterIV,
                                 PHINode *OuterIVNext,
                                 ArrayRef<PHINode *> OuterReducPhis,
                                 ArrayRef<PHINode *> OuterReducNext) {
  const StripMineShape &Shape = Plan.Shape;
  for (const PrimaryExitPhiState &State : Plan.PrimaryExitPhis) {
    PHINode *Phi = State.Phi;
    int Idx = Phi->getBasicBlockIndex(Shape.ExitingBB);
    assert(Idx >= 0 && Phi->getIncomingValue(Idx) == State.IncomingValue &&
           "primary exit phi no longer matches its plan");
    bool PreTest = Plan.preTestOuter();
    Phi->setIncomingBlock(Idx, PreTest ? OuterHeader : OuterLatch);
    switch (State.Kind) {
    case PrimaryExitValueKind::LoopInvariant:
      break;
    case PrimaryExitValueKind::ResumeIV:
      Phi->setIncomingValue(Idx, PreTest ? OuterIV : OuterIVNext);
      break;
    case PrimaryExitValueKind::TruncatedResumeIV: {
      BasicBlock *ExitFrom = PreTest ? OuterHeader : OuterLatch;
      IRBuilder<> B(ExitFrom->getTerminator());
      Value *ExitIV = PreTest ? OuterIV : OuterIVNext;
      Phi->setIncomingValue(
          Idx, B.CreateTrunc(ExitIV, Phi->getType(), "outer.iv.exit"));
      break;
    }
    case PrimaryExitValueKind::LiftedRecurrence:
      assert(State.RecurrenceIndex < OuterReducPhis.size() &&
             "planned recurrence index out of range");
      Phi->setIncomingValue(Idx, PreTest
                                     ? OuterReducPhis[State.RecurrenceIndex]
                                     : OuterReducNext[State.RecurrenceIndex]);
      break;
    }
  }
}

// The blocks and recurrence PHIs of the outer wrapper loop built around the
// inner loop being strip-mined. The skeleton is created up front and filled in
// in phases (outer header, inner-entry clamp, outer latch), so the values are
// threaded through this frame rather than scattered as locals in the caller.
struct OuterLoopFrame {
  BasicBlock *OuterPH = nullptr;
  BasicBlock *OuterHeader = nullptr;
  BasicBlock *InnerEntry = nullptr;
  BasicBlock *OuterLatch = nullptr; // created empty, filled by buildOuterLatch
  PHINode *OuterIV = nullptr;
  PHINode *OuterIVNext = nullptr;
  SmallVector<PHINode *, 4> OuterReducPhis;
  SmallVector<PHINode *, 4> OuterReducNext;
  BranchInst *OuterBr = nullptr;
  Value *InnerLimit = nullptr;
  enum LatchKind { Relational, ExactEndpoint, TripCount };
  LatchKind Kind = Relational;
};

// Create the four outer-loop blocks, reroute the inner preheader into the new
// outer preheader, and build the outer header: the outer IV phi, the lifted
// reduction phis (one per non-IV header phi), and the pre/post-tested entry
// branch. OuterLatch is created empty here so it lands in the right position in
// the function; buildOuterLatch fills it.
static void createOuterSkeleton(StripMinePlan &Plan, Function *F, Type *Ty,
                                Value *InitVal, Value *Limit,
                                OuterLoopFrame &Frame) {
  const StripMineShape &Shape = Plan.Shape;
  LLVMContext &Ctx = F->getContext();

  Frame.OuterPH =
      BasicBlock::Create(Ctx, Shape.Header->getName() + ".outer.ph", F);
  Frame.OuterHeader =
      BasicBlock::Create(Ctx, Shape.Header->getName() + ".outer", F);
  Frame.InnerEntry = BasicBlock::Create(
      Ctx, Shape.Header->getName() + ".outer.inner.entry", F);
  Frame.OuterLatch =
      BasicBlock::Create(Ctx, Shape.Header->getName() + ".outer.latch", F);

  auto *PHBr = cast<BranchInst>(Shape.Preheader->getTerminator());
  for (unsigned I = 0; I < PHBr->getNumSuccessors(); ++I)
    if (PHBr->getSuccessor(I) == Shape.Header)
      PHBr->setSuccessor(I, Frame.OuterPH);

  IRBuilder<> B(Frame.OuterPH);
  B.CreateBr(Frame.OuterHeader);

  B.SetInsertPoint(Frame.OuterHeader);
  Frame.OuterIV = B.CreatePHI(Ty, 2, "outer.iv");
  Frame.OuterIV->addIncoming(InitVal, Frame.OuterPH);
  for (PHINode *HPhi : Plan.LiftedHeaderPhis) {
    PHINode *OP = B.CreatePHI(HPhi->getType(), 2, HPhi->getName() + ".outer");
    OP->addIncoming(HPhi->getIncomingValueForBlock(Shape.Preheader),
                    Frame.OuterPH);
    Frame.OuterReducPhis.push_back(OP);
  }
  if (Plan.preTestOuter()) {
    // OuterCond is "continue the inner batch" so the br targets are fixed
    // regardless of the original branch polarity.
    Value *OuterCond = B.CreateICmp(Shape.ContinuePredicate, Frame.OuterIV,
                                    Limit, "outer.cond");
    B.CreateCondBr(OuterCond, Frame.InnerEntry, Shape.ExitBB);
  } else {
    // A latch-tested source loop executes once even when its continue
    // predicate is initially false. Preserve that behavior by entering the
    // first inner batch unconditionally and testing only at the outer latch.
    B.CreateBr(Frame.InnerEntry);
  }
}

// For an aligned, increasing non-unit induction every full batch consumes
// N * Step and leaves a multiple of Step for the tail. The positive distance
// fits in the unsigned IV width, even when it spans signed zero.
static Constant *getAlignedStep(const StripMinePlan &Plan) {
  // Long counted mode revalidates the signed relational clamp independently
  // of SCEV's fixed-interval trip bound.
  if (!jeandle::isStripMiningEnabled())
    return nullptr;
  auto *Start = dyn_cast<ConstantInt>(Plan.InitVal);
  auto *End = dyn_cast<ConstantInt>(Plan.Limit);
  if (!Start || !End || !Plan.IsSigned || !Plan.Shape.Increasing ||
      Plan.Shape.Inclusive || !Plan.Shape.FirstIterationGuaranteed ||
      Plan.AbsStepN == Plan.ChunkIters)
    return nullptr;
  // A full batch followed by the tail lets the unroller specialize both
  // limits. With repeated full batches an exact trip count can instead
  // introduce a runtime division and a remainder loop for every batch.
  // The signed batch stride can be doubled in the unsigned IV width.
  APInt Distance = End->getValue() - Start->getValue();
  if (Distance.ugt(Plan.AbsStepN.shl(1)))
    return nullptr;
  APInt Step = Plan.AbsStepN.udiv(Plan.ChunkIters);
  if (!Distance.urem(Step).isZero())
    return nullptr;
  // SCEV's no-wrap proof for an equality latch requires a single exit
  // and no abnormal exits once the selected poll has been relocated.
  if (Plan.L->getExitingBlock() != Plan.Shape.Latch)
    return nullptr;
  for (BasicBlock *BB : Plan.L->blocks())
    for (Instruction &I : *BB)
      if (&I != Plan.PollToMove &&
          !isGuaranteedToTransferExecutionToSuccessor(&I))
        return nullptr;
  return ConstantInt::get(Start->getType(), Step);
}

static std::optional<unsigned> getSourceTripEstimate(Loop &L, BranchInst &Br);

// With a variable end, a non-unit step can overshoot the last element.
// The relational latch then needs a new no-wrap proof for each batch.
// Amortize an explicit trip counter only on long, profiled scans.
static bool useStrideTripCount(const StripMinePlan &Plan) {
  const StripMineShape &Shape = Plan.Shape;
  if (!jeandle::isStripMiningEnabled() || Shape.Inclusive ||
      !Shape.Increasing || !Plan.IVPhi->getType()->isIntegerTy(32) ||
      isa<Constant>(Plan.Limit) || Plan.AbsStepN == Plan.ChunkIters ||
      Plan.ChunkIters < 32 || Plan.L->getNumBlocks() != 1 ||
      Shape.Header->getParent()->hasOptSize())
    return false;
  // Keep the relational latch when CheckLoopUnrollPolicy would suppress
  // runtime unrolling for a single group of eight iterations.
  auto Trips = getSourceTripEstimate(*Plan.L, *Shape.ExitingBr);
  return Trips && *Trips > 8;
}

// Fill InnerEntry with the per-batch limit clamp so a batch never exceeds N
// iterations while still respecting the real loop limit. The signed and
// unsigned paths differ only here:
//  - Profiled non-unit strides can use a trip count in either domain.
//  - Other unsigned loops keep the uadd_sat/usub_sat + select clamp.
//  - Signed loops use a residual-distance chunk (emitSignedInnerLimit):
//    sadd_sat/ssub_sat are NOT modeled by ScalarEvolution, so the old clamp
//    left the inner backedge-taken count as SCEVCouldNotCompute and defeated
//    the unroll/vectorize that strip mining exists to enable.
static void clampInnerLimit(StripMinePlan &Plan, Type *Ty, Value *Limit,
                            OuterLoopFrame &Frame) {
  const StripMineShape &Shape = Plan.Shape;
  IRBuilder<> B(Frame.InnerEntry);
  Value *StepN = ConstantInt::get(Ty, Plan.AbsStepN);
  Value *AlignedStep = getAlignedStep(Plan);
  Value *InnerLimit;
  if (useStrideTripCount(Plan)) {
    // For IV < Limit the distance fits in the unsigned IV width, even
    // across signed zero. The post-tested form executes once even if the
    // initial IV is already at or above the limit. In both cases the
    // clamped backedge count is in [0, ChunkIters - 1].
    Value *Distance = B.CreateSub(Limit, Frame.OuterIV, "outer.batch.dist");
    Value *Last = B.CreateSub(Distance, B.getInt32(1), "outer.batch.last");
    if (!Shape.FirstIterationGuaranteed) {
      Value *Entered =
          B.CreateICmp(Shape.ContinuePredicate, Frame.OuterIV, Limit);
      Last = B.CreateSelect(Entered, Last, B.getInt32(0),
                            "outer.batch.last.valid");
    }
    Value *Chunk = B.CreateBinaryIntrinsic(
        Intrinsic::umin, Last, ConstantInt::get(Ty, Plan.AbsStepN - 1), nullptr,
        "outer.batch.chunk");
    Value *Step = ConstantInt::get(Ty, Plan.AbsStepN.udiv(Plan.ChunkIters));
    Value *Backedges = B.CreateUDiv(Chunk, Step, "outer.batch.backedges");
    InnerLimit = B.CreateAdd(Backedges, B.getInt32(1), "outer.batch.trips",
                             /*HasNUW=*/true, /*HasNSW=*/true);
    Frame.Kind = OuterLoopFrame::TripCount;
  } else if (!Plan.IsSigned) {
    Intrinsic::ID SatID =
        Shape.Increasing ? Intrinsic::uadd_sat : Intrinsic::usub_sat;
    Value *BatchEnd =
        B.CreateBinaryIntrinsic(SatID, Frame.OuterIV, StepN,
                                /*FMFSource=*/nullptr, "outer.batch.end");
    Value *KeepEnd = B.CreateICmp(Shape.ContinuePredicate, BatchEnd, Limit,
                                  "outer.cap.cond");
    InnerLimit = B.CreateSelect(KeepEnd, BatchEnd, Limit, "outer.inner.limit");
  } else if (Shape.FirstIterationGuaranteed && !Shape.Inclusive &&
             (AlignedStep || Ty->isIntegerTy(64) ||
              !Plan.L->getExitingBlock() ||
              (Ty->isIntegerTy(32) && Plan.AbsStepN == Plan.ChunkIters &&
               !isa<Constant>(Plan.InitVal)))) {
    // Avoid i128 arithmetic for long inductions. Keep setup small for
    // multi-exit loops too. The outer guard proves a positive distance
    // that fits in the unsigned IV width, even across zero. The clamped
    // advance fits in the signed width and cannot overshoot the limit.
    Value *IV = Frame.OuterIV;
    Value *Distance = Shape.Increasing
                          ? B.CreateSub(Limit, IV, "outer.batch.dist")
                          : B.CreateSub(IV, Limit, "outer.batch.dist");
    Value *Chunk = B.CreateBinaryIntrinsic(Intrinsic::umin, Distance, StepN,
                                           nullptr, "outer.batch.chunk");
    // Expose the minimum positive advance to SCEV. With a reachable
    // endpoint it can bound (advance - step) / step without underflow.
    if (AlignedStep ||
        (Ty->isIntegerTy(32) && Plan.AbsStepN == Plan.ChunkIters &&
         (!Shape.Increasing ||
          (Plan.L->getExitingBlock() && !isa<Constant>(Plan.InitVal))))) {
      Chunk = B.CreateBinaryIntrinsic(
          Intrinsic::umax, Chunk,
          AlignedStep ? AlignedStep : ConstantInt::get(Ty, 1), nullptr,
          AlignedStep ? "outer.batch.advance" : "outer.batch.trips");
      Frame.Kind = Shape.Increasing ? OuterLoopFrame::ExactEndpoint
                                    : OuterLoopFrame::TripCount;
    }
    if (Frame.Kind == OuterLoopFrame::TripCount)
      InnerLimit = Chunk;
    else
      InnerLimit = Shape.Increasing
                       ? B.CreateNSWAdd(IV, Chunk, "outer.inner.limit")
                       : B.CreateNSWSub(IV, Chunk, "outer.inner.limit");
  } else {
    InnerLimit = emitSignedInnerLimit(B, Frame.OuterIV, Limit, Plan.AbsStepN,
                                      Shape.Increasing);
  }
  B.CreateBr(Shape.Header);
  Frame.InnerLimit = InnerLimit;
}

// A continuing unit-stride batch advances by exactly ChunkIters. The
// low bits below its lowest set bit repeat at every batch entry. Expose that
// phase to the unroller with a constant-start induction so it can fold
// periodic tests. Address calculations and deopt state keep the Java IV.
static void exposeBatchPhase(const StripMinePlan &Plan,
                             const OuterLoopFrame &Frame) {
  auto *Start = dyn_cast<ConstantInt>(Plan.InitVal);
  if (!Start || !Plan.Shape.Increasing || Plan.Shape.Inclusive ||
      Plan.AbsStepN != Plan.ChunkIters || Plan.AbsStepN[0])
    return;

  unsigned Bits = Plan.AbsStepN.countr_zero();
  PHINode *Phase = nullptr;
  for (User *U : make_early_inc_range(Plan.IVPhi->users())) {
    auto *And = dyn_cast<BinaryOperator>(U);
    if (!And || And->getOpcode() != Instruction::And || !Plan.L->contains(And))
      continue;
    auto *Mask = dyn_cast<ConstantInt>(And->getOperand(1));
    if (!Mask || Mask->getValue().getActiveBits() > Bits)
      continue;
    if (!Phase) {
      Type *Ty = Plan.IVPhi->getType();
      Phase = PHINode::Create(Ty, 2, "inner.tick", Plan.Shape.Header->begin());
      Phase->addIncoming(Start, Frame.InnerEntry);
      IRBuilder<> B(Plan.ExitCmp);
      Value *Next =
          B.CreateAdd(Phase, ConstantInt::get(Ty, 1), "inner.tick.next");
      Phase->addIncoming(Next, Plan.Shape.Latch);
    }
    And->setOperand(0, Phase);
  }
}

// Rewire the inner loop to run as one batch: repoint each header phi's
// preheader incoming at InnerEntry (fed by the outer recurrence), set the latch
// exit compare to the clamped per-batch limit, and redirect the exiting
// branch's exit edge to the outer latch so a completed batch feeds the next
// outer iteration instead of leaving the loop.
static void rewireInnerHeaderForBatch(StripMinePlan &Plan,
                                      OuterLoopFrame &Frame) {
  const StripMineShape &Shape = Plan.Shape;
  ArrayRef<PHINode *> LiftedHeaderPhis = Plan.LiftedHeaderPhis;

  int PHIdx = Plan.IVPhi->getBasicBlockIndex(Shape.Preheader);
  Plan.IVPhi->setIncomingBlock(PHIdx, Frame.InnerEntry);
  Plan.IVPhi->setIncomingValue(PHIdx, Frame.OuterIV);
  for (size_t I = 0; I < LiftedHeaderPhis.size(); ++I) {
    int Ix = LiftedHeaderPhis[I]->getBasicBlockIndex(Shape.Preheader);
    LiftedHeaderPhis[I]->setIncomingBlock(Ix, Frame.InnerEntry);
    LiftedHeaderPhis[I]->setIncomingValue(Ix, Frame.OuterReducPhis[I]);
  }

  exposeBatchPhase(Plan, Frame);
  Value *Bound = Frame.InnerLimit;
  auto Pred = Shape.ContinuePredicate;
  if (Frame.Kind != OuterLoopFrame::Relational) {
    // The endpoint is reachable exactly, including the final partial
    // batch. Keep the original induction for addressing and deopt state.
    Pred = ICmpInst::ICMP_NE;
    Plan.ExitCmp->setSameSign(false);
    if (Frame.Kind == OuterLoopFrame::TripCount) {
      Type *Ty = Plan.IVPhi->getType();
      auto *Tick = PHINode::Create(Ty, 2, "inner.tick", Shape.Header->begin());
      Tick->addIncoming(ConstantInt::get(Ty, 0), Frame.InnerEntry);
      IRBuilder<> B(Plan.ExitCmp);
      Value *Next =
          B.CreateAdd(Tick, ConstantInt::get(Ty, 1), "inner.tick.next",
                      /*HasNUW=*/true, /*HasNSW=*/true);
      Tick->addIncoming(Next, Shape.Latch);
      Plan.ExitCmp->setOperand(1 - Shape.LimitOperandIdx, Next);
    }
  }
  Plan.ExitCmp->setOperand(Shape.LimitOperandIdx, Bound);
  if (Shape.LimitOperandIdx == 0)
    Pred = CmpInst::getSwappedPredicate(Pred);
  if (Shape.ExitSuccessorIdx == 0)
    Pred = CmpInst::getInversePredicate(Pred);
  Plan.ExitCmp->setPredicate(Pred);
  Shape.ExitingBr->setSuccessor(Shape.ExitSuccessorIdx, Frame.OuterLatch);
}

// Build the outer latch: the batch-boundary recurrence next-values (one input
// each, fed from the inner exiting block), the back-edge branch (a pre-tested
// outer loop returns unconditionally to the outer header; a post-tested one
// re-tests the continue predicate here), and the second incomings of the outer
// header phis that close the outer recurrence cycle.
static void buildOuterLatch(StripMinePlan &Plan, Type *Ty, Value *Limit,
                            OuterLoopFrame &Frame) {
  const StripMineShape &Shape = Plan.Shape;
  ArrayRef<PHINode *> LiftedHeaderPhis = Plan.LiftedHeaderPhis;

  IRBuilder<> B(Frame.OuterLatch);
  Frame.OuterIVNext = B.CreatePHI(Ty, 1, "outer.iv.next");
  Frame.OuterIVNext->addIncoming(Shape.ResumeIV, Shape.ExitingBB);
  for (PHINode *HPhi : LiftedHeaderPhis) {
    PHINode *NP =
        B.CreatePHI(HPhi->getType(), 1, HPhi->getName() + ".outer.next");
    NP->addIncoming(HPhi->getIncomingValueForBlock(Shape.Latch),
                    Shape.ExitingBB);
    Frame.OuterReducNext.push_back(NP);
  }
  if (Plan.preTestOuter()) {
    Frame.OuterBr = B.CreateBr(Frame.OuterHeader);
  } else {
    Value *OuterCond = B.CreateICmp(Shape.ContinuePredicate, Frame.OuterIVNext,
                                    Limit, "outer.cond");
    Frame.OuterBr = B.CreateCondBr(OuterCond, Frame.OuterHeader, Shape.ExitBB);
  }
  Frame.OuterIV->addIncoming(Frame.OuterIVNext, Frame.OuterLatch);
  for (size_t I = 0; I < Frame.OuterReducPhis.size(); ++I)
    Frame.OuterReducPhis[I]->addIncoming(Frame.OuterReducNext[I],
                                         Frame.OuterLatch);
}

// A side exit or an llvm.expect hint cannot supply the required frequencies.
static std::optional<unsigned> getSourceTripEstimate(Loop &L, BranchInst &Br) {
  if (!L.getExitingBlock() || hasBranchWeightOrigin(Br))
    return std::nullopt;
  // The generic loop attribute reader sign-extends narrow operands.
  if (auto *MD = findOptionMDForLoop(&L, LLVMLoopEstimatedTripCount)) {
    auto *Count = mdconst::dyn_extract<ConstantInt>(MD->getOperand(1));
    if (!Count || Count->isZero() || Count->getValue().getActiveBits() > 32)
      return std::nullopt;
    return Count->getZExtValue();
  }
  // The branch-weight reader requires both weights to fit in uint32_t.
  auto *Weights = getValidBranchWeightMDNode(Br);
  if (!Weights)
    return std::nullopt;
  for (const MDOperand &Op : drop_begin(Weights->operands()))
    if (mdconst::extract<ConstantInt>(Op)->getValue().getActiveBits() > 32)
      return std::nullopt;
  return getLoopEstimatedTripCount(&L);
}

// Approximate the distribution by the mean source trip count. Each batch
// takes one inner exit, and a pre-tested outer loop tests once more at exit.
static void updateBatchProfile(StripMinePlan &Plan, OuterLoopFrame &Frame) {
  auto &Shape = Plan.Shape;
  auto &Inner = *Shape.ExitingBr;
  auto Trips = getSourceTripEstimate(*Plan.L, Inner);
  jeandle::dropSourceTripCount(*Plan.L);
  if (!Trips) {
    Inner.setMetadata(LLVMContext::MD_prof, nullptr);
    return;
  }
  uint32_t Batches = divideCeil(*Trips, Plan.ChunkIters);
  uint32_t Weights[] = {*Trips - Batches, Batches};
  if (Shape.ExitSuccessorIdx == 0)
    std::swap(Weights[0], Weights[1]);
  setBranchWeights(Inner, Weights, /*IsExpected=*/false);
  bool PreTest = Plan.preTestOuter();
  auto *Outer = PreTest ? Frame.OuterHeader->getTerminator() : Frame.OuterBr;
  setBranchWeights(*Outer, {PreTest ? Batches : Batches - 1, 1},
                   /*IsExpected=*/false);
}

// A full batch followed by one pure iteration can end with straight-line
// arithmetic and a return poll. Keep the boundary poll until the normal
// unroll cost model has actually exposed that path.
static bool isTailArithmetic(Instruction &I) {
  return isa<BinaryOperator, CastInst, ICmpInst, SelectInst>(I) &&
         isSafeToSpeculativelyExecute(&I);
}

static bool isPlainPoll(const CallInst &Poll) {
  return isSafepointPoll(Poll) && !Poll.isConvergent() &&
         Poll.getNumOperandBundles() == 1 &&
         Poll.getOperandBundle(LLVMContext::OB_deopt) &&
         !Poll.hasFnAttr(jeandle::Attribute::StatepointID) &&
         !Poll.hasFnAttr(jeandle::Attribute::StatepointNumPatchBytes) &&
         !Poll.hasFnAttr(jeandle::Attribute::StripMinedExitPoll);
}

static CallInst *getTerminalBatchReturn(const StripMinePlan &Plan,
                                        ScalarEvolution &SE) {
  if (!Plan.ExitCoverage || Plan.ChunkIters < 2 ||
      Plan.L->getNumBlocks() != 1 || Plan.L->getParentLoop() ||
      !isPlainPoll(*Plan.PollToMove) ||
      jeandle::isStripMinedPoll(*Plan.PollToMove) ||
      !isa<ReturnInst>(Plan.Shape.ExitBB->getTerminator()))
    return nullptr;
  auto *ReturnPoll =
      dyn_cast<CallInst>(&*Plan.Shape.ExitBB->getFirstNonPHIIt());
  if (!ReturnPoll || !isPlainPoll(*ReturnPoll) ||
      !isa<ReturnInst>(ReturnPoll->getNextNode()) ||
      jeandle::isStripMinedPoll(*ReturnPoll))
    return nullptr;
  unsigned Cost = 0;
  for (Instruction &I : *Plan.Shape.Header) {
    if (&I == Plan.PollToMove || isa<PHINode, BranchInst>(I))
      continue;
    if (++Cost > 8 || !isTailArithmetic(I))
      return nullptr;
  }
  unsigned Trips = SE.getSmallConstantTripCount(Plan.L);
  return Trips && Trips - 1 == Plan.ChunkIters ? ReturnPoll : nullptr;
}

static void simplifyTerminalBatch(Function &F, FunctionAnalysisManager &AM,
                                  WeakTrackingVH ReturnPoll) {
  AM.invalidate(F, PreservedAnalyses::none());
  LoopPassManager LPM;
  LPM.addPass(IndVarSimplifyPass(/*WidenIndVars=*/false));
  LPM.addPass(LoopFullUnrollPass());
  FunctionPassManager PM;
  PM.addPass(createFunctionToLoopPassAdaptor(std::move(LPM)));
  PM.addPass(SimplifyCFGPass());
  PM.run(F, AM);

  // The original exit poll must still be the last operation. Inspect
  // only its own block, outside all loops, with no intervening calls,
  // memory accesses, or exceptional control flow.
  auto *End = dyn_cast_or_null<CallInst>(ReturnPoll);
  if (!End || !isPlainPoll(*End) || !isa<ReturnInst>(End->getNextNode()) ||
      AM.getResult<LoopAnalysis>(F).getLoopFor(End->getParent()))
    return;
  unsigned Cost = 0;
  for (Instruction *I = End->getPrevNode(); I; I = I->getPrevNode()) {
    if (jeandle::isStripMinedPoll(*I) && isPlainPoll(cast<CallInst>(*I))) {
      I->eraseFromParent();
      return;
    }
    if (++Cost > 8 || !isTailArithmetic(*I))
      return;
  }
}

void applyStripMinePlan(StripMinePlan &Plan) {
  Loop *L = Plan.L;
  StripMineShape &Shape = Plan.Shape;
  CallInst *PollToMove = Plan.PollToMove;
  uint64_t N = Plan.ChunkIters;
  Value *InitVal = Plan.InitVal;
  Value *Limit = Plan.Limit;

  Function *F = Shape.Header->getParent();
  Type *Ty = Plan.IVPhi->getType();

  if (!Shape.Inclusive && (!isGuaranteedNotToBeUndefOrPoison(InitVal) ||
                           !isGuaranteedNotToBeUndefOrPoison(Limit))) {
    IRBuilder<> StableBuilder(Shape.Preheader->getTerminator());
    auto [StableInit, StableLimit] =
        freezeLoopOperands(L, InitVal, Limit, StableBuilder, "exclusive");
    Limit = StableLimit;
    InitVal = StableInit;
  }

  OuterLoopFrame Frame;
  // The update-specific range proof covers every executed update,
  // including the final side-exiting iteration. Preserve that fact in IR so
  // fresh analyses can revalidate the bounded inner recurrence without relying
  // on a poll attribute.
  if (auto *Update = dyn_cast<BinaryOperator>(Shape.ResumeIV)) {
    if (Plan.IsSigned)
      Update->setHasNoSignedWrap();
    else if (Shape.Increasing || Update->getOpcode() == Instruction::Sub)
      Update->setHasNoUnsignedWrap();
  }
  createOuterSkeleton(Plan, F, Ty, InitVal, Limit, Frame);
  clampInnerLimit(Plan, Ty, Limit, Frame);
  rewireInnerHeaderForBatch(Plan, Frame);
  buildOuterLatch(Plan, Ty, Limit, Frame);
  updateBatchProfile(Plan, Frame);

  // Relocate the back-edge poll onto the outer back-edge (cloned, with its
  // deopt state remapped to the outer recurrences and tagged as the
  // strip-mined poll that certifies the inner loop's bounded coverage).
  relocatePollToOuterLatch(Plan, Frame.OuterIVNext, Frame.OuterReducNext,
                           Frame.OuterBr);

  // Rewrite the primary-exit LCSSA PHI incomings to the outer skeleton's exit
  // boundary, using the recurrence role recorded by the plan.
  fixupPrimaryExitPhis(Plan, Frame.OuterHeader, Frame.OuterLatch, Frame.OuterIV,
                       Frame.OuterIVNext, Frame.OuterReducPhis,
                       Frame.OuterReducNext);

  // Drop the selected back-edge poll after cloning it to the outer backedge.
  // The subsequent poll-elimination stage removes any other inner-loop polls
  // only after validating the complete strip-mined structure.
  PollToMove->eraseFromParent();

  if (!jeandle::isStripMiningEnabled())
    addStringMetadataToLoop(L, jeandle::Metadata::LongCountedInner, N);

  LLVM_DEBUG(dbgs() << "  strip-mine: wrapped loop " << Shape.Header->getName()
                    << " (N=" << N << ", inclusive=" << Shape.Inclusive
                    << ", batch-stride=" << Plan.AbsStepN.getLimitedValue()
                    << ", relocated poll to outer back-edge)\n");
}

} // namespace

PreservedAnalyses
SafepointLoopLimitVersioning::run(Function &F, FunctionAnalysisManager &AM) {
  if (!jeandle::isSafepointEliminationEnabled() ||
      !jeandle::isRootJavaMethodFunction(F))
    return PreservedAnalyses::all();
  // Interval 1 is degenerate: the miner refuses a batch below 2 iterations,
  // so versioning would only clone a slow path that is never strip-mined.
  if (jeandle::getLoopStripMiningIter() == 1)
    return PreservedAnalyses::all();
  LLVM_DEBUG(dbgs() << "loop-limit-versioning running on " << F.getName()
                    << "\n");

  jeandle::SafepointWorkBudget Work;
  if (!Work.spend(F.getInstructionCount()))
    return PreservedAnalyses::all();
  auto &LI = AM.getResult<LoopAnalysis>(F);
  if (LI.empty())
    return PreservedAnalyses::all();
  ReversePostOrderTraversal<const Function *> RPOT(&F);
  if (containsIrreducibleCFG<const BasicBlock *>(RPOT, LI))
    return PreservedAnalyses::all();
  auto &DT = AM.getResult<DominatorTreeAnalysis>(F);
  auto &SE = AM.getResult<ScalarEvolutionAnalysis>(F);
  jeandle::SafepointLoopAnalysis A(LI, DT, SE, Work);
  unsigned CloneBudget = VersioningCloneBudget;
  SmallVector<LoopLimitPlan, 4> Plans;
  auto Loops = LI.getLoopsInPreorder();
  for (Loop *L : llvm::reverse(Loops)) {
    if (!CloneBudget || !A.checkLoop(*L))
      break;
    auto Plan = planLoopLimit(*L, A, AM, CloneBudget);
    if (!Plan || Work.exhausted())
      continue;
    CloneBudget -= Plan->Guard.Clone.Cost;
    Plans.push_back(std::move(*Plan));
  }
  for (auto &Plan : Plans) {
    versionLoopWithLimitGuard(Plan.L, Plan.Shape, Plan.Init, Plan.Limit,
                              Plan.Guard, "loop_limit", LI, DT,
                              AM.getResult<AssumptionAnalysis>(F));
    cast<BinaryOperator>(Plan.Shape.ResumeIV)->setHasNoSignedWrap(true);
  }
  return Plans.empty() ? PreservedAnalyses::all() : PreservedAnalyses::none();
}

void SafepointStripMining::printPipeline(
    raw_ostream &OS, function_ref<StringRef(StringRef)> MapClassName2PassName) {
  if (Mode == SafepointStripMiningMode::LongCountedLoop) {
    OS << "jeandle-long-counted-loop";
    return;
  }
  static_cast<PassInfoMixin<SafepointStripMining> *>(this)->printPipeline(
      OS, MapClassName2PassName);
  OS << '<';
  OS << modeName(Mode);
  if (DeferEmptyLoopDeletion)
    OS << ";defer-empty-loop-deletion";
  OS << '>';
}

PreservedAnalyses SafepointStripMining::run(Function &F,
                                            FunctionAnalysisManager &AM) {
  bool LongCounted = Mode == SafepointStripMiningMode::LongCountedLoop;
  if (!jeandle::isSafepointEliminationEnabled() ||
      !jeandle::isRootJavaMethodFunction(F) ||
      LongCounted == jeandle::isStripMiningEnabled())
    return PreservedAnalyses::all();

  if (Mode == SafepointStripMiningMode::InclusiveLoopVersioning &&
      !jeandle::isInclusiveLoopVersioningEnabled())
    return PreservedAnalyses::all();

  LLVM_DEBUG(dbgs() << (LongCounted ? "long-counted-loop" : "strip-mining")
                    << "<" << modeName(Mode) << "> running on " << F.getName()
                    << "\n");

  bool Versioning = Mode == SafepointStripMiningMode::InclusiveLoopVersioning;
  unsigned CloneBudget = VersioningCloneBudget;
  jeandle::SafepointWorkBudget Work;
  if (!Work.spend(F.getInstructionCount()))
    return PreservedAnalyses::all();
  auto &LI = AM.getResult<LoopAnalysis>(F);
  if (LI.empty())
    return PreservedAnalyses::all();
  ReversePostOrderTraversal<const Function *> RPOT(&F);
  if (containsIrreducibleCFG<const BasicBlock *>(RPOT, LI))
    return PreservedAnalyses::all();
  auto &DT = AM.getResult<DominatorTreeAnalysis>(F);
  auto &SE = AM.getResult<ScalarEvolutionAnalysis>(F);
  bool Changed = false;
  auto Loops = LI.getLoopsInPreorder();
  if (!Versioning && jeandle::getLoopStripMiningIter() != 1)
    for (Loop *L : Loops) {
      if (!Work.spend() || !Work.checkDepth(*L))
        break;
      Changed |= normalizeLatch(*L, SE, DT, LongCounted);
    }
  jeandle::SafepointLoopAnalysis A(LI, DT, SE, Work);

  // Collect proofs before editing the CFG. Innermost loops are disjoint and
  // in LCSSA with dedicated exits. An exit can be a sibling's preheader, but
  // the exit PHIs keep their identity and each plan edits only its own edges.
  SmallVector<StripMinePlan, 4> Plans;
  for (Loop *L : llvm::reverse(Loops)) {
    if (!A.checkLoop(*L))
      break;
    if (DeferEmptyLoopDeletion) {
      bool Deferred = false;
      for (Loop *Ancestor = L; Ancestor; Ancestor = Ancestor->getParentLoop())
        Deferred |= A.isEmptyLoopCandidate(*Ancestor);
      if (Deferred) {
        LLVM_DEBUG(dbgs() << "  strip-mining: skip "
                          << L->getHeader()->getName()
                          << ": empty-loop deletion candidate\n");
        continue;
      }
    }
    auto Plan = buildStripMinePlan(L, AM, A, Mode, CloneBudget);
    if (!Plan || Work.exhausted() || !Plan->stillStructurallyValid(LI, DT))
      continue;
    if (Versioning)
      CloneBudget -= Plan->RuntimeGuard->Clone.Cost;
    else {
      Plan->ExitCoverage = findExitCoverage(*L, Plan->Shape.ExitBB, A);
      A.excludePlannedPolls(*L);
    }
    Plans.push_back(std::move(*Plan));
  }

  // The unroll pipeline works on the whole function. Run it early only
  // when the terminal batch is the only loop, leaving unrelated loops
  // and their coverage proofs untouched.
  CallInst *TerminalReturn = nullptr;
  if (!Versioning && !LongCounted && Loops.size() == 1 && Plans.size() == 1)
    TerminalReturn = getTerminalBatchReturn(Plans.front(), SE);

  // Versioning maintains DT/LI for cloning. Plain wrapping only uses the
  // unchanged block membership of each source loop. Never query SE or
  // MemorySSA after moving a poll.
  for (auto &Plan : Plans) {
    if (Versioning)
      versionLoopWithLimitGuard(Plan.L, Plan.Shape, Plan.InitVal, Plan.Limit,
                                *Plan.RuntimeGuard, "inclusive", LI, DT,
                                AM.getResult<AssumptionAnalysis>(F));
    else
      applyStripMinePlan(Plan);
  }
  if (TerminalReturn)
    simplifyTerminalBatch(F, AM, TerminalReturn);
  return !Changed && Plans.empty() ? PreservedAnalyses::all()
                                   : PreservedAnalyses::none();
}
