//===- SafepointPollElimination.cpp - Safepoint poll elimination ---------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/SafepointPollElimination.h"
#include "llvm/ADT/DepthFirstIterator.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/CycleAnalysis.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/TargetTransformInfo.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/BasicBlock.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Debug.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Utils/LoopUtils.h"
#include "llvm/Transforms/Utils/ScalarEvolutionExpander.h"

using namespace llvm;

#define DEBUG_TYPE "safepoint-poll-elimination"

namespace {

using jeandle::isSafepoint;
using jeandle::isSafepointPoll;
using jeandle::RequiredPolls;

static bool isRequiredBatchPoll(CallInst &Poll) {
  return jeandle::isStripMinedPoll(Poll) ||
         Poll.hasFnAttr(jeandle::Attribute::StripMinedExitPoll);
}

static cl::opt<bool> EnableBranchPollCoalescing(
    "jeandle-enable-branch-poll-coalescing", cl::Hidden, cl::init(false),
    cl::desc("Override profile-guided coalescing of polls across branches."));

[[maybe_unused]] StringRef modeName(SafepointPollEliminationMode Mode) {
  switch (Mode) {
  case SafepointPollEliminationMode::Early:
    return "early";
  case SafepointPollEliminationMode::AfterStripMining:
    return "after-strip-mining";
  case SafepointPollEliminationMode::LoopDeletionPrep:
    return "loop-deletion-prep";
  }
  llvm_unreachable("unknown SafepointPollEliminationMode");
}

// Removing the last side effect from each arm allows SimplifyCFG to turn
// the diamond into selects. Charge the more expensive speculative arm and
// the selects against the estimated cost of mispredicting this branch.
static void findProfitableDiamond(BasicBlock &BB,
                                  const TargetTransformInfo &TTI,
                                  SmallPtrSetImpl<BasicBlock *> &Sources) {
  auto *Br = dyn_cast<BranchInst>(BB.getTerminator());
  uint64_t True, False;
  if (!Br || !Br->isConditional() || !extractBranchWeights(*Br, True, False) ||
      !True || !False)
    return;
  BasicBlock *Left = Br->getSuccessor(0), *Right = Br->getSuccessor(1);
  BasicBlock *Join = Left->getSingleSuccessor();
  if (!Join || Left == Right || Right->getSingleSuccessor() != Join ||
      Left->getSinglePredecessor() != &BB ||
      Right->getSinglePredecessor() != &BB || !Join->hasNPredecessors(2))
    return;

  auto Minority = BranchProbability::getBranchProbability(std::min(True, False),
                                                          True + False);
  if (Minority.getCompl() >= TTI.getPredictableBranchThreshold())
    return;
  InstructionCost Penalty = TTI.getBranchMispredictPenalty();
  if (!Penalty.isValid() || Penalty <= 0)
    return;
  InstructionCost Budget(Minority.scale(Penalty.getValue()));
  InstructionCost SelectCost = 0;
  for (PHINode &Phi : Join->phis()) {
    SelectCost += TTI.getCmpSelInstrCost(
        Instruction::Select, Phi.getType(), Br->getCondition()->getType(),
        CmpInst::BAD_ICMP_PREDICATE, TTI::TCK_Latency);
    if (SelectCost > Budget)
      return;
  }

  bool HasPoll = false;
  for (BasicBlock *Arm : {Left, Right}) {
    InstructionCost Cost = SelectCost;
    for (Instruction &I : *Arm) {
      if (isSafepointPoll(I)) {
        HasPoll = true;
        continue;
      }
      if (I.isTerminator() || I.isDebugOrPseudoInst())
        continue;
      if (!isSafeToSpeculativelyExecute(&I))
        return;
      Cost += TTI.getInstructionCost(&I, TTI::TCK_Latency);
      if (Cost > Budget)
        return;
    }
  }
  if (HasPoll)
    Sources.insert({&BB, Left, Right});
}

// Keep proofs within one loop iteration and one ownership region. Later loop
// deletion or strip mining can then change a child without invalidating an
// outside poll's replacement. Cutting backedges also prevents circular proofs.
bool canPropagateCoverage(
    BasicBlock *From, BasicBlock *To, LoopInfo &LI, DominatorTree &DT,
    const SmallPtrSetImpl<BasicBlock *> &ProfiledSources) {
  if (LI.getLoopFor(From) != LI.getLoopFor(To) || DT.dominates(To, From))
    return false;
  if (EnableBranchPollCoalescing || ProfiledSources.contains(From))
    return true;
  // Retain branch-local side effects by default. Removing them can expose
  // speculation of both arms and lengthen dependent computations after O3.
  // A returning invoke still covers its unique normal continuation.
  if (To->getSinglePredecessor() != From)
    return false;
  if (auto *Invoke = dyn_cast<InvokeInst>(From->getTerminator()))
    return Invoke->getNormalDest() == To;
  // A terminating deoptimization side exit remains a control-flow barrier
  // after polls are removed, so it does not expose speculation of both arms.
  if (auto *Branch = dyn_cast<BranchInst>(From->getTerminator()))
    if (Branch->isConditional()) {
      unsigned OtherIndex = Branch->getSuccessor(0) == To ? 1 : 0;
      BasicBlock *Other = Branch->getSuccessor(OtherIndex);
      return Other->getTerminatingDeoptimizeCall() != nullptr;
    }
  return From->getSingleSuccessor() == To;
}

bool collapseRedundantPolls(Function &F, LoopInfo &LI, DominatorTree &DT,
                            const TargetTransformInfo &TTI, bool NonLoopOnly,
                            jeandle::SafepointWorkBudget &Work) {
  if (Work.exhausted())
    return false;
  SmallPtrSet<BasicBlock *, 16> ProfiledSources;
  DenseMap<BasicBlock *, bool> CallsAtExit;
  SmallPtrSet<CallInst *, 16> CallCovered;
  ReversePostOrderTraversal<Function *> RPOT(&F);
  // Only calls, which are never deleted, generate forward coverage. Using
  // candidate polls in both directions could make their proofs depend on one
  // another and delete every poll on an acyclic path.
  for (BasicBlock *BB : RPOT) {
    if (!Work.spend(BB->size() + pred_size(BB) + 1))
      return false;
    if (!EnableBranchPollCoalescing.getNumOccurrences())
      findProfitableDiamond(*BB, TTI, ProfiledSources);
    bool Covered =
        !pred_empty(BB) &&
        llvm::all_of(predecessors(BB), [&](BasicBlock *Pred) {
          return canPropagateCoverage(Pred, BB, LI, DT, ProfiledSources) &&
                 CallsAtExit.lookup(Pred);
        });
    for (Instruction &I : *BB) {
      if (jeandle::isGuaranteedSafepointCall(I)) {
        Covered = true;
      } else if (isSafepointPoll(I)) {
        if (Covered)
          CallCovered.insert(cast<CallInst>(&I));
      } else if (!isGuaranteedToTransferExecutionToSuccessor(&I)) {
        Covered = false;
      }
    }
    CallsAtExit[BB] = Covered;
  }

  DenseMap<BasicBlock *, bool> SafepointsAtEntry;
  SmallVector<CallInst *, 16> Redundant;
  // Postorder visits successors before predecessors, except at cut backedges.
  // A deleted poll depends only on later retained cuts or immutable calls;
  // therefore the complete deletion plan cannot contain a dependency cycle.
  for (BasicBlock *BB : post_order(&F)) {
    if (!Work.spend(BB->size() + succ_size(BB) + 1))
      return false;
    bool Covered =
        !succ_empty(BB) && llvm::all_of(successors(BB), [&](BasicBlock *Succ) {
          return canPropagateCoverage(BB, Succ, LI, DT, ProfiledSources) &&
                 SafepointsAtEntry.lookup(Succ);
        });
    bool Eligible = !NonLoopOnly || !LI.getLoopFor(BB);
    for (Instruction &I : llvm::reverse(*BB)) {
      if (isSafepointPoll(I)) {
        auto *Poll = cast<CallInst>(&I);
        if (Eligible && !isRequiredBatchPoll(*Poll) &&
            (Covered || CallCovered.contains(Poll)))
          Redundant.push_back(Poll);
        else
          Covered = true;
      } else if (jeandle::isGuaranteedSafepointCall(I)) {
        Covered = true;
      } else if (!isGuaranteedToTransferExecutionToSuccessor(&I)) {
        Covered = false;
      }
    }
    SafepointsAtEntry[BB] = Covered;
  }

  // Budget exhaustion above leaves the entire source poll set untouched.
  for (CallInst *Poll : Redundant) {
    LLVM_DEBUG(dbgs() << "  collapse: erased a redundant poll in "
                      << Poll->getParent()->getName() << "\n");
    Poll->eraseFromParent();
  }
  return !Redundant.empty();
}

// Apply only after the entire loop tree has a complete retention plan. Each
// poll belongs to exactly one loop, including polls selected by ancestors.
static bool deleteLoopPolls(Loop &L, LoopInfo &LI,
                            const RequiredPolls &Retained,
                            SafepointPollEliminationMode Mode) {
  bool Changed = false;
  [[maybe_unused]] unsigned Total = 0, Kept = 0;
  for (BasicBlock *BB : L.blocks()) {
    if (LI.getLoopFor(BB) != &L)
      continue;
    for (Instruction &I : make_early_inc_range(*BB)) {
      if (!isSafepointPoll(I))
        continue;
      ++Total;
      auto &Poll = cast<CallInst>(I);
      if (Retained.contains(&Poll) || isRequiredBatchPoll(Poll)) {
        ++Kept;
        continue;
      }
      I.eraseFromParent();
      Changed = true;
    }
  }
  LLVM_DEBUG(if (Total) dbgs()
             << "  poll-elimination<" << modeName(Mode) << "> loop "
             << L.getHeader()->getName() << ": retained-poll-cut (kept " << Kept
             << " of " << Total << ")\n");
  return Changed;
}

struct EmptyLoopExitValueCheck {
  PHINode *Phi;
  const SCEV *ExitValue;
};

struct EmptyLoopPollRemovalPlan {
  Loop *L;
  BasicBlock *Preheader;
  SmallVector<CallInst *, 2> Polls;
  SmallVector<EmptyLoopExitValueCheck, 2> ExitValues;
  // Exit phis whose incoming value is computed in the loop but is used only by
  // dead LCSSA phi chains (or nothing). No state needs preserving for them;
  // their incoming value is poisoned on apply so deleting the loop leaves no
  // dangling use.
  SmallVector<PHINode *, 2> DeadExitPhis;
};

bool hasOnlyDeoptStateUses(PHINode &Phi, Loop &L,
                           jeandle::SafepointWorkBudget &Work,
                           bool &ReachesSafepoint) {
  SmallVector<PHINode *, 8> Pending{&Phi};
  SmallPtrSet<PHINode *, 8> Visited;
  while (!Pending.empty()) {
    auto *Current = Pending.pop_back_val();
    if (!Visited.insert(Current).second)
      continue;
    for (Use &U : Current->uses()) {
      if (!Work.spend())
        return false;
      auto *I = dyn_cast<Instruction>(U.getUser());
      if (!I)
        return false;
      if (jeandle::isSafepoint(*I)) {
        auto *CB = dyn_cast<CallBase>(I);
        if (!CB || !CB->isBundleOperand(&U) ||
            !CB->isOperandBundleOfType(LLVMContext::OB_deopt, U.getOperandNo()))
          return false;
        ReachesSafepoint = true;
        continue;
      }
      if (I->isDebugOrPseudoInst())
        continue;
      auto *Next = dyn_cast<PHINode>(I);
      if (!Next || L.contains(Next))
        return false;
      Pending.push_back(Next);
    }
  }
  return true;
}

// A loop is empty for this transform only when it contains pure control/IV
// computation plus direct Jeandle polls. Memory accesses and other calls stay
// out of scope even when LLVM could otherwise prove them dead.
std::optional<EmptyLoopPollRemovalPlan>
buildEmptyLoopPollRemovalPlan(Loop *L, DominatorTree &DT, ScalarEvolution &SE,
                              jeandle::SafepointLoopAnalysis &A) {
  if (!A.checkLoop(*L) || !L->isLCSSAForm(DT) || !L->hasDedicatedExits())
    return std::nullopt;

  BasicBlock *Preheader = L->getLoopPreheader();
  BasicBlock *ExitingBlock = L->getExitingBlock();
  BasicBlock *ExitBlock = L->getUniqueExitBlock();
  if (!Preheader || !ExitingBlock || !ExitBlock || ExitBlock->isEHPad() ||
      ExitBlock->getSinglePredecessor() != ExitingBlock)
    return std::nullopt;

  auto *PreheaderBr = dyn_cast<BranchInst>(Preheader->getTerminator());
  if (!PreheaderBr || !PreheaderBr->isUnconditional() ||
      PreheaderBr->getSuccessor(0) != L->getHeader())
    return std::nullopt;

  // Every loop in the region being removed must be known to terminate. This
  // permits deleting an empty loop nest as one transaction, including the
  // descendant poll on which an enclosing loop's coverage depends.
  for (Loop *Nested : L->getLoopsInPreorder())
    if (isa<SCEVCouldNotCompute>(SE.getConstantMaxBackedgeTakenCount(Nested)))
      return std::nullopt;

  SmallVector<CallInst *, 2> Polls;
  for (BasicBlock *BB : L->blocks()) {
    for (Instruction &I : *BB) {
      if (isSafepointPoll(I)) {
        Polls.push_back(cast<CallInst>(&I));
        continue;
      }
      if (isa<CallBase>(I) || I.mayReadOrWriteMemory() ||
          I.mayHaveSideEffects())
        return std::nullopt;
    }
  }
  if (Polls.empty())
    return std::nullopt;
  // Only ancestors outside the deleted nest can require one of its polls. An
  // ancestor inside the nest disappears in the same transaction.
  jeandle::AncestorPollRequirements AncestorRequirements =
      jeandle::computeAncestorPollRequirements(*L, A);
  for (CallInst *P : Polls)
    if (AncestorRequirements.isRequired(*P, DT))
      return std::nullopt;

  SCEVExpander Rewriter(SE, "jeandle-empty-loop-check");
  SmallVector<EmptyLoopExitValueCheck, 2> ExitValues;
  SmallVector<PHINode *, 2> DeadExitPhis;
  // Keep this narrow: reconstruct values that survive solely for safepoint
  // deopt state, not general reductions with observable live-outs.
  for (PHINode &Phi : ExitBlock->phis()) {
    if (Phi.getNumIncomingValues() != 1 ||
        Phi.getIncomingBlock(0) != ExitingBlock)
      return std::nullopt;

    Value *Incoming = Phi.getIncomingValue(0);
    auto *IncomingInst = dyn_cast<Instruction>(Incoming);
    if (!IncomingInst || !L->contains(IncomingInst))
      continue;

    bool ReachesSafepoint = false;
    if (!hasOnlyDeoptStateUses(Phi, *L, A.Work, ReachesSafepoint))
      return std::nullopt;
    if (!ReachesSafepoint) {
      // The phi is dead state (unused, or feeds only dead LCSSA phi chains),
      // not a live-out. It must not block deletion; poison its in-loop
      // incoming on apply so no dangling use remains.
      DeadExitPhis.push_back(&Phi);
      continue;
    }
    if (!SE.isSCEVable(Phi.getType()))
      return std::nullopt;

    const SCEV *ExitValue = SE.getSCEVAtScope(IncomingInst, L->getParentLoop());
    if (isa<SCEVCouldNotCompute>(ExitValue) ||
        !SE.isLoopInvariant(ExitValue, L) ||
        !Rewriter.isSafeToExpandAt(ExitValue, Preheader->getTerminator()))
      return std::nullopt;
    ExitValues.push_back({&Phi, ExitValue});
  }
  return EmptyLoopPollRemovalPlan{L, Preheader, std::move(Polls),
                                  std::move(ExitValues),
                                  std::move(DeadExitPhis)};
}

void applyEmptyLoopPollRemovalPlan(const EmptyLoopPollRemovalPlan &Plan,
                                   LoopInfo &LI, DominatorTree &DT,
                                   ScalarEvolution &SE) {
  SCEVExpander Rewriter(SE, "jeandle-empty-loop-delete");
  for (const EmptyLoopExitValueCheck &ExitValue : Plan.ExitValues) {
    Value *Replacement =
        Rewriter.expandCodeFor(ExitValue.ExitValue, ExitValue.Phi->getType(),
                               Plan.Preheader->getTerminator());
    ExitValue.Phi->setIncomingValue(0, Replacement);
  }
  for (PHINode *Phi : Plan.DeadExitPhis)
    Phi->setIncomingValue(0, PoisonValue::get(Phi->getType()));

  LLVM_DEBUG(dbgs() << "  loop-deletion-prep: deleting "
                    << Plan.L->getHeader()->getName() << " and "
                    << Plan.Polls.size() << " poll(s)\n");
  for (CallInst *P : Plan.Polls)
    P->eraseFromParent();
  deleteDeadLoop(Plan.L, &DT, &SE, &LI);
}

static bool completeLoopPollDeletion(LoopInfo &LI, DominatorTree &DT,
                                     ScalarEvolution &SE,
                                     SafepointPollEliminationMode Mode,
                                     bool DeferEmptyLoopDeletion,
                                     jeandle::SafepointWorkBudget &Work,
                                     ArrayRef<Loop *> Loops) {
  jeandle::SafepointLoopAnalysis A(LI, DT, SE, Work);
  SmallPtrSet<Loop *, 8> DeferredEmptyLoops;
  if (DeferEmptyLoopDeletion) {
    for (Loop *L : Loops) {
      if (DeferredEmptyLoops.contains(L))
        continue;
      if (!buildEmptyLoopPollRemovalPlan(L, DT, SE, A))
        continue;
      for (Loop *Nested : L->getLoopsInPreorder())
        DeferredEmptyLoops.insert(Nested);
    }
  }

  RequiredPolls Retained;
  // Retain the polls of the blocks a loop owns directly, or with Nested also
  // those of the loops it contains. The set only grows, so ancestors, which
  // are planned later, can rely on these polls.
  auto RetainPolls = [&](Loop &L, bool Nested) {
    for (BasicBlock *BB : L.blocks()) {
      if (!Nested && LI.getLoopFor(BB) != &L)
        continue;
      if (!Work.spend(BB->size()))
        return false;
      for (Instruction &I : *BB)
        if (isSafepointPoll(I))
          Retained.insert(cast<CallInst>(&I));
    }
    return true;
  };
  // Empty-loop deletion is a separate atomic transaction. Until it succeeds,
  // keep its polls available to the ancestor coverage plan.
  for (Loop *L : DeferredEmptyLoops)
    if (!RetainPolls(*L, false))
      return false;
  for (Loop *L : llvm::reverse(Loops)) {
    if (DeferredEmptyLoops.contains(L))
      continue;
    if (A.retainPolls(*L, Retained))
      continue;
    // A budget spent here cannot back any later proof either.
    if (Work.exhausted())
      return false;
    // A backedge path of this loop has neither a poll nor a call. The loop
    // is as uncovered before the plan as after it, so it keeps every poll in
    // its blocks, those of the nested loops included, and the other loops
    // keep their plans.
    if (!RetainPolls(*L, true))
      return false;
  }
  if (Work.exhausted())
    return false;

  bool Changed = false;
  for (Loop *L : llvm::reverse(Loops)) {
    if (!DeferredEmptyLoops.contains(L))
      Changed |= deleteLoopPolls(*L, LI, Retained, Mode);
  }
  return Changed;
}

} // namespace

bool jeandle::SafepointLoopAnalysis::isEmptyLoopCandidate(Loop &L) {
  auto [It, Inserted] = EmptyCache.try_emplace(&L);
  if (Inserted)
    It->second = buildEmptyLoopPollRemovalPlan(&L, DT, SE, *this).has_value();
  return It->second;
}

void SafepointPollElimination::printPipeline(
    raw_ostream &OS, function_ref<StringRef(StringRef)> MapClassName2PassName) {
  static_cast<PassInfoMixin<SafepointPollElimination> *>(this)->printPipeline(
      OS, MapClassName2PassName);
  OS << '<';
  switch (Mode) {
  case SafepointPollEliminationMode::Early:
    OS << "early";
    break;
  case SafepointPollEliminationMode::AfterStripMining:
    OS << "after-strip-mining";
    break;
  case SafepointPollEliminationMode::LoopDeletionPrep:
    OS << "loop-deletion-prep";
    break;
  }
  if (DeferEmptyLoopDeletion)
    OS << ";defer-empty-loop-deletion";
  OS << '>';
}

PreservedAnalyses SafepointPollElimination::run(Function &F,
                                                FunctionAnalysisManager &AM) {
  if (!jeandle::isSafepointEliminationEnabled() ||
      !jeandle::isRootJavaMethodFunction(F))
    return PreservedAnalyses::all();

  LLVM_DEBUG(dbgs() << "poll-elimination<" << modeName(Mode) << "> running on "
                    << F.getName() << "\n");

  auto &LI = AM.getResult<LoopAnalysis>(F);
  ReversePostOrderTraversal<const Function *> RPOT(&F);
  bool HasIrreducibleCFG = containsIrreducibleCFG<const BasicBlock *>(RPOT, LI);
  if (HasIrreducibleCFG &&
      Mode == SafepointPollEliminationMode::LoopDeletionPrep)
    return PreservedAnalyses::all();

  jeandle::SafepointWorkBudget Work;
  if (Mode == SafepointPollEliminationMode::LoopDeletionPrep) {
    auto &DT = AM.getResult<DominatorTreeAnalysis>(F);
    auto &SE = AM.getResult<ScalarEvolutionAnalysis>(F);
    bool Changed = false;
    while (!Work.exhausted()) {
      jeandle::SafepointLoopAnalysis A(LI, DT, SE, Work);
      std::optional<EmptyLoopPollRemovalPlan> Plan;
      for (Loop *L : LI.getLoopsInPreorder()) {
        Plan = buildEmptyLoopPollRemovalPlan(L, DT, SE, A);
        if (Plan || Work.exhausted())
          break;
      }
      if (!Plan || Work.exhausted())
        break;
      // An ancestor may depend on a sibling's poll. Commit one proof and
      // recompute coverage on the new CFG before considering the next nest.
      applyEmptyLoopPollRemovalPlan(*Plan, LI, DT, SE);
      Changed = true;
    }
    Changed |= collapseRedundantPolls(
        F, LI, DT, AM.getResult<TargetIRAnalysis>(F), false, Work);
    return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
  }

  bool NonLoopOnly = Mode == SafepointPollEliminationMode::Early &&
                     jeandle::isStripMiningEnabled();
  auto &DT = AM.getResult<DominatorTreeAnalysis>(F);
  bool Changed = false;
  if (!NonLoopOnly && !LI.empty()) {
    // Indvars can preserve a bound learned before rewriting an exit test.
    // Require the removal proof to be reproducible from the current IR.
    auto PA = PreservedAnalyses::all();
    PA.abandon<ScalarEvolutionAnalysis>();
    AM.invalidate(F, PA);
    auto &SE = AM.getResult<ScalarEvolutionAnalysis>(F);
    auto Loops = LI.getLoopsInPreorder();
    if (HasIrreducibleCFG) {
      // A natural loop may contain an irreducible cycle, or supply its
      // only poll. Optimize only entire, independently reducible SCCs.
      auto &CI = AM.getResult<CycleAnalysis>(F);
      SmallPtrSet<Loop *, 8> Independent;
      for (Cycle *Top : CI.toplevel_cycles()) {
        Loop *Root = LI.getLoopFor(Top->getHeader());
        if (Root && Root->getHeader() == Top->getHeader() &&
            Root->getNumBlocks() == Top->getNumBlocks() &&
            llvm::all_of(depth_first(Top), [&](Cycle *C) {
              return Work.spend() && C->isReducible();
            }))
          Independent.insert(Root);
      }
      llvm::erase_if(Loops, [&](Loop *L) {
        return !Independent.contains(L->getOutermostLoop());
      });
    }
    Changed |= completeLoopPollDeletion(
        LI, DT, SE, Mode, DeferEmptyLoopDeletion && !HasIrreducibleCFG, Work,
        Loops);
  }

  if (!HasIrreducibleCFG)
    Changed |= collapseRedundantPolls(
        F, LI, DT, AM.getResult<TargetIRAnalysis>(F), NonLoopOnly, Work);
  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}
