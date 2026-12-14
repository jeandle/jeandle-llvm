//===- ConstrainedMainChecks.cpp - Small checked loops --------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/ConstrainedMainChecks.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/BranchProbabilityInfo.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/SimplifyQuery.h"
#include "llvm/Analysis/TargetTransformInfo.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Utils/LoopConstrainer.h"
#include "llvm/Transforms/Utils/LoopPeel.h"
#include "llvm/Transforms/Utils/LoopUtils.h"

using namespace llvm;
using namespace llvm::PatternMatch;

static cl::opt<bool> EnableConstrainedMainChecks(
    "jeandle-constrained-main-checks", cl::init(true), cl::Hidden,
    cl::desc("Constrain small unit-forward loops after a checked prefix"));

namespace {
struct Check {
  BranchInst *Branch;
  Value *Length;
};

// The parser expands Start, and the increasing constrainer expands End.
// Constants and unknowns reuse existing values; each integer min/max with N
// operands emits at most N - 1 intrinsics. Count operand occurrences rather
// than unique nodes so that sharing or expander reuse can only reduce the cost.
// Other SCEV forms need their own expansion bound before they can be admitted.
std::optional<unsigned> expansionCost(const SCEV *Start, const SCEV *End) {
  SmallVector<const SCEV *, 16> Worklist{Start, End};
  unsigned Work = 0, Cost = 0;
  while (!Worklist.empty()) {
    const SCEV *S = Worklist.pop_back_val();
    if (++Work > 128)
      return std::nullopt;
    if (isa<SCEVConstant, SCEVUnknown>(S))
      continue;
    auto *MinMax = dyn_cast<SCEVMinMaxExpr>(S);
    if (!MinMax || !S->getType()->isIntegerTy() ||
        MinMax->getNumOperands() > 128 - Work - Worklist.size())
      return std::nullopt;
    Cost += MinMax->getNumOperands() - 1;
    append_range(Worklist, MinMax->operands());
  }
  return Cost;
}

// This deliberately covers only direct unit-forward checks. In particular,
// no mathematical endpoint arithmetic or speculative memory operation is
// needed.
bool constrain(Loop &L, FunctionAnalysisManager &FAM) {
  Function &F = *L.getHeader()->getParent();
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
  auto &AC = FAM.getResult<AssumptionAnalysis>(F);
  auto &BPI = FAM.getResult<BranchProbabilityAnalysis>(F);
  auto &ORE = FAM.getResult<OptimizationRemarkEmitterAnalysis>(F);
  BasicBlock *Header = L.getHeader(), *Latch = L.getLoopLatch();
  BasicBlock *Preheader = L.getLoopPreheader();
  if (!L.isInnermost() || !L.isLoopSimplifyForm() || !L.isLCSSAForm(DT) ||
      !Preheader || !Latch || L.getNumBlocks() > 8 ||
      findOptionMDForLoop(&L, "llvm.loop.jeandle.check.versioned"))
    return false;
  auto *BI = dyn_cast<BranchInst>(Latch->getTerminator());
  auto *Cmp = BI && BI->isConditional() ? dyn_cast<ICmpInst>(BI->getCondition())
                                        : nullptr;
  if (!Cmp || !Cmp->isEquality())
    return false;
  unsigned Continue = Cmp->getPredicate() == ICmpInst::ICMP_NE ? 0 : 1;
  if (BI->getSuccessor(Continue) != Header ||
      L.contains(BI->getSuccessor(1 - Continue)))
    return false;
  BranchProbability Exit = BPI.getEdgeProbability(Latch, 1 - Continue);
  if (Exit.isUnknown() || Exit.isZero())
    return false;
  // Use the original weights at the threshold. A fixed-point approximation
  // of a 1/10 exit probability rounds up and its reciprocal truncates to 9.
  uint64_t Trips = Exit.scaleByInverse(1);
  uint64_t TrueWeight, FalseWeight;
  if (extractBranchWeights(*BI, TrueWeight, FalseWeight)) {
    uint64_t ExitWeight = Continue ? TrueWeight : FalseWeight;
    if (!ExitWeight)
      return false;
    Trips = (TrueWeight + FalseWeight) / ExitWeight;
  }
  if (Trips < 2 || Trips >= 10)
    return false;

  Value *Next = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
  if (L.isLoopInvariant(Next))
    std::swap(Next, Limit);
  Value *IVValue;
  if (!Next->getType()->isIntegerTy(32) || !L.isLoopInvariant(Limit) ||
      !match(Next, m_Add(m_Value(IVValue), m_One())))
    return false;
  auto *IV = dyn_cast<PHINode>(IVValue);
  if (!IV || IV->getParent() != Header || IV->getNumIncomingValues() != 2 ||
      IV->getIncomingValueForBlock(Latch) != Next)
    return false;
  Value *Start = IV->getIncomingValueForBlock(Preheader);
  if (!SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_SLT, SE.getSCEV(Start),
                                   SE.getSCEV(Limit)))
    return false;
  Instruction *Point = Preheader->getTerminator();
  if (!jeandle::isCheckValueDefined(Start, &AC, Point, &DT) ||
      !jeandle::isCheckValueDefined(Limit, &AC, Point, &DT))
    return false;

  SmallVector<Check, 2> Checks;
  auto &TTI = FAM.getResult<TargetIRAnalysis>(F);
  InstructionCost BodyCost = 0;
  unsigned Instructions = 0, HeaderPhis = 0, ExitPhis = 0, OutsideUses = 0;
  uint64_t StateOperands = 0;
  bool HasAssumes = false;
  for (PHINode &Phi : Header->phis()) {
    (void)Phi;
    if (++HeaderPhis > 8)
      return false;
  }
  SmallVector<BasicBlock *, 4> Exits;
  L.getUniqueExitBlocks(Exits);
  for (BasicBlock *ExitBB : Exits)
    for (PHINode &Phi : ExitBB->phis()) {
      (void)Phi;
      if (++ExitPhis > 16)
        return false;
    }
  for (BasicBlock *BB : L.blocks()) {
    if (BB->hasAddressTaken() ||
        BB->getTerminator()->getMetadata("loop_constrainer.loop.clone"))
      return false;
    for (Instruction &I : *BB) {
      if (++Instructions > 48 || I.isEHPad() || I.getType()->isTokenTy())
        return false;
      BodyCost += TTI.getInstructionCost(&I, TargetTransformInfo::TCK_CodeSize);
      if (!BodyCost.isValid() || BodyCost > 64)
        return false;
      for (User *U : I.users())
        if (auto *UseI = dyn_cast<Instruction>(U))
          if (!L.contains(UseI) && ++OutsideUses > 64)
            return false;
      if (auto *CB = dyn_cast<CallBase>(&I)) {
        if (!jeandle::canCloneCheckCall(*CB))
          return false;
        HasAssumes |= isa<AssumeInst>(CB);
        StateOperands += CB->getNumTotalBundleOperands();
        if (3 * StateOperands > 4096)
          return false;
      }
    }
    if (BB == Latch)
      continue;
    auto *CheckBr = dyn_cast<BranchInst>(BB->getTerminator());
    if (!CheckBr)
      return false;
    if (CheckBr->isUnconditional()) {
      if (!L.contains(CheckBr->getSuccessor(0)))
        return false;
      continue;
    }
    auto *Test = dyn_cast<ICmpInst>(CheckBr->getCondition());
    if (!Test || Test->getPredicate() != ICmpInst::ICMP_ULT ||
        Test->getOperand(0) != IV || !L.contains(CheckBr->getSuccessor(0)) ||
        L.contains(CheckBr->getSuccessor(1)) || !DT.dominates(BB, Latch))
      return false;
    Value *Length = Test->getOperand(1);
    if (!L.isLoopInvariant(Length) ||
        !jeandle::isCheckValueDefined(Length, &AC, Point, &DT) ||
        !isKnownNonNegative(Length,
                            SimplifyQuery(F.getDataLayout(), &DT, &AC, Point)))
      return false;
    if (auto *I = dyn_cast<Instruction>(Length))
      if (!DT.dominates(I, Point))
        return false;
    Checks.push_back({CheckBr, Length});
    if (Checks.size() > 2)
      return false;
  }
  // Reserve the two prefix copies and recovery, plus bounded header/exit
  // PHI repair and CFG plumbing. State operands are counted separately from
  // instructions: one safepoint can carry a large inlined Java frame.
  unsigned AddedIR =
      3 * Instructions + 8 * HeaderPhis + 4 * ExitPhis + 4 * OutsideUses + 64;
  if (Checks.empty() || !canPeel(&L) || AddedIR > 512 ||
      F.getInstructionCount() + AddedIR >
          jeandle::CheckGrowthBudget::MaxInstructions)
    return false;
  // SCEV may flatten an available invariant minimum and expand it again.
  // Reserve the complete expansion before normalizing or peeling the loop.
  // The ordered unit latch uses the existing invariant limit without an
  // adjustment; prefix peeling does not expand a backedge count.
  const SCEV *End = SE.getSCEV(Limit);
  for (const Check &C : Checks)
    End = SE.getUMinExpr(End, SE.getSCEV(C.Length));
  auto ExpansionIR = expansionCost(SE.getSCEV(Start), End);
  if (!ExpansionIR)
    return false;
  AddedIR += *ExpansionIR;
  if (AddedIR > 512 ||
      !jeandle::CheckGrowthBudget(F).fits(AddedIR, 3 * StateOperands))
    return false;

  // Unit increments from a signed start below the bound reach it without
  // signed wrapping. Express that entry proof in the parser's ordered form.
  IRBuilder<> Builder(BI);
  Value *Ordered = Builder.CreateICmpSLT(Next, Limit, "main.ordered");
  BI->setCondition(Ordered);
  if (Continue != 0)
    BI->swapSuccessors();
  SE.forgetLoop(&L);
  const char *Failure = nullptr;
  auto Structure = LoopStructure::parseLoopStructure(SE, L, true, Failure);
  if (!Structure) {
    BI->setCondition(Cmp);
    if (Continue != 0)
      BI->swapSuccessors();
    cast<Instruction>(Ordered)->eraseFromParent();
    SE.forgetLoop(&L);
    return false;
  }
  // Preserve genuinely short executions before paying for the constrained
  // range. The checked prefix retains each original exit and failure state.
  ValueToValueMapTy PeeledValues;
  if (!peelLoop(&L, 2, false, &LI, &SE, DT, &AC, true, PeeledValues))
    return true;
  // The value map covers only the last iteration. Rediscover both copies
  // lazily, including when the remaining loop cannot be constrained.
  if (HasAssumes)
    AC.clear();
  // Peeling leaves a suffix of the already proved ordered iteration space.
  // The recurrence, step and limit are unchanged; its entry value and the
  // dedicated latch exit are the only fields changed by the peeling utility.
  Structure->IndVarStart = IV->getIncomingValueForBlock(L.getLoopPreheader());
  Structure->LatchExit = BI->getSuccessor(Structure->LatchBrExitIdx);

  // Every accepted length is in [0, INT_MAX]. An unsigned entry comparison
  // with their minimum excludes negative OSR starts. For an admitted start,
  // signed start < limit then proves limit positive, so unsigned ordering
  // describes exactly the original iteration space. The checked post loop
  // receives every rejected entry and the first exhausted range, retaining
  // exception order, partial effects, and original deoptimization state.
  Structure->IsSignedPredicate = false;
  LoopConstrainer::SubRanges Ranges;
  Ranges.HighLimit = End;
  Loop *Recovery = nullptr;
  auto RecordLoop = [&](Loop *NewLoop, bool) { Recovery = NewLoop; };
  LoopConstrainer Constrainer(L, LI, RecordLoop, *Structure, SE, DT,
                              IV->getType(), Ranges);
  if (!Constrainer.run())
    return true;
  finalizeClonedLoop(Recovery->getBlocks(), "postloop", AC);
  for (const Check &C : Checks)
    C.Branch->setCondition(ConstantInt::getTrue(F.getContext()));
  addStringMetadataToLoop(&L, "llvm.loop.jeandle.check.versioned", 1);
  if (Recovery)
    addStringMetadataToLoop(Recovery, "llvm.loop.jeandle.check.versioned", 1);
  // A bypassed negative start fails the first check. A nonnegative bypassed
  // start is below the original limit, so it must be at/above some length.
  // Likewise a unit main exit before the original limit equals the minimum
  // length. Hence recovery must fail one of the collected checks. Their
  // success blocks dominate the latch: retain every preceding effect and
  // specialize only the last check, whose passing suffix is unreachable.
  BranchInst *Last = nullptr;
  unsigned RecoveryChecks = 0;
  if (Recovery) {
    for (BasicBlock *BB : Recovery->blocks()) {
      auto *Branch = dyn_cast<BranchInst>(BB->getTerminator());
      auto *Test = Branch && Branch->isConditional()
                       ? dyn_cast<ICmpInst>(Branch->getCondition())
                       : nullptr;
      auto *Index = Test ? dyn_cast<PHINode>(Test->getOperand(0)) : nullptr;
      if (!Test || Test->getPredicate() != ICmpInst::ICMP_ULT || !Index ||
          Index->getParent() != Recovery->getHeader() ||
          !Recovery->contains(Branch->getSuccessor(0)) ||
          Recovery->contains(Branch->getSuccessor(1)))
        continue;
      bool KnownLength = llvm::any_of(Checks, [&](const Check &C) {
        return C.Length == Test->getOperand(1);
      });
      if (!KnownLength || !DT.dominates(BB, Recovery->getLoopLatch()))
        continue;
      ++RecoveryChecks;
      if (!Last || DT.dominates(Last->getParent(), BB))
        Last = Branch;
    }
  }
  if (Last && RecoveryChecks == Checks.size())
    Last->setCondition(ConstantInt::getFalse(F.getContext()));
  ORE.emit([&] {
    return OptimizationRemark("jeandle-constrained-main-checks", "Main",
                              Header->getTerminator())
           << "constrained a unit-forward main with checked recovery";
  });
  return true;
}
} // namespace

PreservedAnalyses ConstrainedMainChecks::run(Function &F,
                                             FunctionAnalysisManager &FAM) {
  if (!EnableConstrainedMainChecks || F.isDeclaration() ||
      F.getInstructionCount() > jeandle::CheckGrowthBudget::MaxInstructions ||
      !F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation))
    return PreservedAnalyses::all();
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  unsigned Visited = 0;
  for (Loop *L : LI.getLoopsInPreorder()) {
    if (++Visited > 128)
      break;
    // A function pass stops after mutation; no stale analysis or loop list is
    // used after the public constrainer updates the CFG and loop hierarchy.
    if (constrain(*L, FAM))
      return PreservedAnalyses::none();
  }
  return PreservedAnalyses::all();
}
