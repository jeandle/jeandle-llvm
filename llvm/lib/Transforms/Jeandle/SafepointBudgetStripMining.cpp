//===- SafepointBudgetStripMining.cpp - Bounded poll batches -------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/SafepointBudgetStripMining.h"
#include "LoopInduction.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/MemorySSA.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Debug.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/LoopUtils.h"

using namespace llvm;

#define DEBUG_TYPE "safepoint-budget-strip-mining"

namespace {

constexpr StringLiteral CloneCostMetadata =
    "jeandle.safepoint.clone.instructions";

// The clone cost charges every PHI in the loop and in a repaired exit block
// one unit per incoming value. A reference that leaves the loop body as a
// loop-carried value therefore adds its header PHI, any merge PHI and a longer
// exit PHI. The limit leaves room for a few of them in a loop whose body alone
// would be well below it.
cl::opt<unsigned> MaxLoopCloneInstructions(
    "jeandle-safepoint-max-loop-clone-instructions", cl::Hidden, cl::init(160),
    cl::desc(
        "Maximum clone cost including control flow, PHIs and call operands."));
cl::opt<unsigned> MaxFunctionCloneInstructions(
    "jeandle-safepoint-max-function-clone-instructions", cl::Hidden,
    cl::init(512),
    cl::desc("Cumulative polling-batch clone budget per function."));

// Both rewrites redirect the unique preheader and latch edges to new blocks.
// An indirect destination can also be encoded as a blockaddress operand.
bool hasRedirectableEdges(Loop &L) {
  BasicBlock *Latch = L.getLoopLatch();
  return Latch && isa<BranchInst>(Latch->getTerminator()) &&
         isa<BranchInst>(L.getLoopPreheader()->getTerminator()) &&
         llvm::count(successors(Latch), L.getHeader()) == 1;
}

CallInst *findMovablePoll(Loop &L, LoopInfo &LI, DominatorTree &DT,
                          ScalarEvolution &SE, FunctionAnalysisManager &AM,
                          jeandle::SafepointLoopAnalysis &A) {
  if (!L.isInnermost() || !L.isLoopSimplifyForm() || !L.isLCSSAForm(DT) ||
      !hasRedirectableEdges(L) || jeandle::isMarkedStripMinedInner(L) ||
      jeandle::loopWithinPollBudget(L, SE) || A.hasCoverage(L, true))
    return nullptr;

  // Moving a poll must not cross exception, convergence or token protocols.
  for (BasicBlock *BB : L.blocks()) {
    if (BB->isEHPad() || BB->hasAddressTaken())
      return nullptr;
    for (Instruction &I : *BB) {
      if (I.getType()->isTokenTy())
        return nullptr;
      if (auto *CB = dyn_cast<CallBase>(&I))
        if (isa<InvokeInst>(CB) || CB->isConvergent() || CB->cannotDuplicate())
          return nullptr;
    }
  }
  SmallVector<BasicBlock *, 4> Exits;
  L.getUniqueExitBlocks(Exits);
  if (llvm::any_of(Exits, [](BasicBlock *BB) { return BB->isEHPad(); }))
    return nullptr;

  auto Requirements = jeandle::computeAncestorPollRequirements(L, A);
  jeandle::RequiredPolls Empty;
  CallInst *Poll = jeandle::findKeepOne(L, LI, DT, Empty);
  if (!Poll || !Poll->arg_empty() || Requirements.isRequired(*Poll, DT))
    return nullptr;
  auto &MSSA =
      AM.getResult<MemorySSAAnalysis>(*L.getHeader()->getParent()).getMSSA();
  if (!jeandle::canRelocateSafepointPoll(*Poll, L, MSSA))
    return nullptr;
  for (unsigned I = 0; I != Poll->getNumOperandBundles(); ++I)
    for (const Use &U : Poll->getOperandBundleAt(I).Inputs)
      if (U->getType()->isTokenTy())
        return nullptr;
  return Poll;
}

// The counter is tested only on continuing iterations. Model a full batch:
// one test transfers control to the poll and all others take the backedge.
// Natural exits retain their independent probabilities.
void setBatchWeights(BranchInst *Branch, uint64_t Iterations) {
  uint32_t Continue = std::min<uint64_t>(Iterations - 1, UINT32_MAX);
  setBranchWeights(*Branch, {Continue, 1}, /*IsExpected=*/false);
}

// Versioning marks the source backedge. When a batch check becomes the
// latch, keep that identity on the new backedge to avoid recursively
// cloning an already checked fallback.
void transferVersionedLoopID(BasicBlock *From, BranchInst *To) {
  auto *Branch = From->getTerminator();
  if (auto *ID = Branch->getMetadata(LLVMContext::MD_loop))
    if (findOptionMDForLoopID(ID, "llvm.loop.jeandle.check.versioned")) {
      To->setMetadata(LLVMContext::MD_loop, ID);
      Branch->setMetadata(LLVMContext::MD_loop, nullptr);
    }
}

// The source exit edges and their values remain untouched. Only the continuing
// backedge is split: the independent counter either starts another source
// iteration, or leaves the bounded inner loop and polls before the next batch.
void wrapLoop(Loop &L, CallInst &Poll, uint64_t Budget) {
  BasicBlock *Header = L.getHeader();
  BasicBlock *Preheader = L.getLoopPreheader();
  BasicBlock *Latch = L.getLoopLatch();
  Function *F = Header->getParent();
  LLVMContext &C = F->getContext();
  BasicBlock *Outer =
      BasicBlock::Create(C, Header->getName() + ".batch", F, Header);
  BasicBlock *Check =
      BasicBlock::Create(C, Header->getName() + ".batch.check", F);
  BasicBlock *PollBB =
      BasicBlock::Create(C, Header->getName() + ".batch.poll", F);
  BranchInst *OuterBr = BranchInst::Create(Header, Outer);
  BranchInst *PollBr = BranchInst::Create(Outer, PollBB);

  DenseMap<Value *, Value *> BoundaryValues;
  auto AtBoundary = [&](Value *V) -> Value * {
    if (L.isLoopInvariant(V))
      return V;
    auto It = BoundaryValues.find(V);
    if (It != BoundaryValues.end())
      return It->second;
    auto *Phi = PHINode::Create(V->getType(), 1, V->getName() + ".batch.state",
                                PollBB->begin());
    Phi->addIncoming(V, Check);
    BoundaryValues[V] = Phi;
    return Phi;
  };

  SmallVector<PHINode *, 8> HeaderPhis;
  for (PHINode &Phi : Header->phis())
    HeaderPhis.push_back(&Phi);
  for (PHINode *Phi : HeaderPhis) {
    Value *Initial = Phi->getIncomingValueForBlock(Preheader);
    Value *Next = Phi->getIncomingValueForBlock(Latch);
    auto *OuterPhi = PHINode::Create(
        Phi->getType(), 2, Phi->getName() + ".batch", OuterBr->getIterator());
    OuterPhi->addIncoming(Initial, Preheader);
    OuterPhi->addIncoming(AtBoundary(Next), PollBB);
    Phi->setIncomingValue(Phi->getBasicBlockIndex(Preheader), OuterPhi);
    Phi->replaceIncomingBlockWith(Preheader, Outer);
    Phi->replaceIncomingBlockWith(Latch, Check);
  }

  auto *Tick =
      PHINode::Create(Type::getInt64Ty(C), 2, "batch.tick", Header->begin());
  Tick->addIncoming(ConstantInt::get(Tick->getType(), 0), Outer);
  IRBuilder<> B(Check);
  auto *NextTick = cast<BinaryOperator>(B.CreateAdd(
      Tick, ConstantInt::get(Tick->getType(), 1), "batch.tick.next"));
  NextTick->setHasNoUnsignedWrap();
  NextTick->setHasNoSignedWrap(Budget <= INT64_MAX);
  Tick->addIncoming(NextTick, Check);
  Value *Continue = B.CreateICmpULT(
      NextTick, ConstantInt::get(Tick->getType(), Budget), "batch.more");
  auto *CheckBr = B.CreateCondBr(Continue, Header, PollBB);
  setBatchWeights(CheckBr, Budget);
  transferVersionedLoopID(Latch, CheckBr);

  SmallVector<OperandBundleDef, 2> Bundles;
  for (unsigned I = 0; I != Poll.getNumOperandBundles(); ++I) {
    auto Bundle = Poll.getOperandBundleAt(I);
    SmallVector<Value *, 8> Inputs;
    for (const Use &U : Bundle.Inputs)
      Inputs.push_back(AtBoundary(U.get()));
    Bundles.emplace_back(Bundle.getTagName().str(), Inputs);
  }
  auto *Relocated = CallBase::Create(&Poll, Bundles, PollBr->getIterator());
  Relocated->addFnAttr(Attribute::get(C, jeandle::Attribute::StripMinedPoll));
  Poll.eraseFromParent();

  Preheader->getTerminator()->replaceSuccessorWith(Header, Outer);
  Latch->getTerminator()->replaceSuccessorWith(Header, Check);
}

// A clone plan is read-only until every structural, coverage and growth check
// succeeds. The original blocks will execute one complete polling iteration.
struct PollingIterationPlan {
  Loop *Source;
  jeandle::SafepointClonePlan Clone;
};

std::optional<PollingIterationPlan>
planPollingIteration(Loop &L, jeandle::SafepointLoopAnalysis &A,
                     unsigned RemainingCloneBudget) {
  if (!L.isInnermost() || !L.isLoopSimplifyForm() || !L.isLCSSAForm(A.DT) ||
      !hasRedirectableEdges(L) || !L.isSafeToClone() ||
      jeandle::isMarkedStripMinedInner(L) || A.isExempt(L) ||
      A.hasCoverage(L, true) || !A.hasCoverage(L) || A.isEmptyLoopCandidate(L))
    return std::nullopt;

  unsigned Budget =
      std::min(MaxLoopCloneInstructions.getValue(), RemainingCloneBudget);
  auto Clone = jeandle::planSafepointClone(L, Budget, A.Work);
  if (!Clone)
    return std::nullopt;
  bool HasPoll = false;
  for (BasicBlock *BB : L.blocks()) {
    if (BB->isEHPad() || BB->hasAddressTaken())
      return std::nullopt;
    for (Instruction &I : *BB) {
      if (I.getType()->isTokenTy() ||
          (I.isTerminator() && !isa<BranchInst, SwitchInst>(&I)))
        return std::nullopt;
      for (Value *Operand : I.operands())
        if (Operand->getType()->isTokenTy())
          return std::nullopt;
      auto *CB = dyn_cast<CallBase>(&I);
      if (!CB)
        continue;
      if (!isa<CallInst>(CB) || CB->isConvergent() || CB->cannotDuplicate() ||
          CB->hasFnAttr(Attribute::ReturnsTwice) ||
          CB->hasFnAttr(jeandle::Attribute::StatepointID))
        return std::nullopt;
      if (jeandle::isSafepointPoll(I)) {
        if (!CB->arg_empty() || !CB->use_empty())
          return std::nullopt;
        HasPoll = true;
      }
    }
  }
  SmallVector<BasicBlock *, 4> Exits;
  L.getUniqueExitBlocks(Exits);
  if (!HasPoll ||
      llvm::any_of(Exits, [](BasicBlock *BB) { return BB->isEHPad(); }))
    return std::nullopt;

  // A fast natural exit can skip the polling iteration completely. Every
  // ancestor must therefore have coverage independent of all source polls.
  auto Requirements = jeandle::computeAncestorPollRequirements(L, A);
  if (!Requirements.Complete || !Requirements.Polls.empty())
    return std::nullopt;
  return PollingIterationPlan{&L, std::move(*Clone)};
}

void clonePollingIteration(const PollingIterationPlan &Plan, uint64_t Budget,
                           AssumptionCache &AC) {
  Loop &L = *Plan.Source;
  BasicBlock *Header = L.getHeader();
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Preheader = L.getLoopPreheader();
  Function *F = Header->getParent();
  LLVMContext &C = F->getContext();

  struct CarriedState {
    PHINode *Phi;
    Value *Initial;
    Value *Next;
  };
  SmallVector<CarriedState, 8> State;
  for (PHINode &Phi : Header->phis())
    State.push_back({&Phi, Phi.getIncomingValueForBlock(Preheader),
                     Phi.getIncomingValueForBlock(Latch)});

  // Split off a branch-only preheader so its side effects run just once.
  // These are innermost loops. Clone just their blocks without consulting
  // the dominator tree or loop forest during the batch of CFG edits.
  BasicBlock *Outer = Preheader->splitBasicBlock(
      Preheader->getTerminator()->getIterator(), "batch.outer");
  ValueToValueMapTy VMap;
  SmallVector<BasicBlock *, 8> ClonedBlocks;
  auto CloneBlock = [&](BasicBlock *BB) {
    BasicBlock *Copy = CloneBasicBlock(BB, VMap, ".fast", F);
    VMap[BB] = Copy;
    ClonedBlocks.push_back(Copy);
    Copy->moveBefore(Header);
  };
  CloneBlock(Outer);
  for (BasicBlock *BB : L.blocks())
    CloneBlock(BB);
  remapInstructionsInBlocks(ClonedBlocks, VMap);
  finalizeClonedLoop(ClonedBlocks, "fast", AC);
  auto Mapped = [&](Value *V) -> Value * {
    auto It = VMap.find(V);
    return It == VMap.end() ? V : static_cast<Value *>(It->second);
  };
  auto *FastHeader = cast<BasicBlock>(Mapped(Header));
  auto *FastLatch = cast<BasicBlock>(Mapped(Latch));
  auto *FastPreheader = cast<BasicBlock>(Mapped(Outer));

  for (const auto &Incoming : Plan.Clone.ExitPhiIncomings)
    Incoming.Phi->addIncoming(Mapped(Incoming.IncomingValue),
                              cast<BasicBlock>(Mapped(Incoming.ExitingBB)));

  BasicBlock *Check = BasicBlock::Create(C, "batch.check", F);
  for (const CarriedState &S : State) {
    auto *OuterPhi =
        PHINode::Create(S.Phi->getType(), 2, S.Phi->getName() + ".batch",
                        Outer->getTerminator()->getIterator());
    OuterPhi->addIncoming(S.Initial, Preheader);
    OuterPhi->addIncoming(S.Next, Latch);
    auto *FastPhi = cast<PHINode>(Mapped(S.Phi));
    FastPhi->setIncomingValue(FastPhi->getBasicBlockIndex(FastPreheader),
                              OuterPhi);
    FastPhi->replaceIncomingBlockWith(FastLatch, Check);
    // Capture by incoming-edge role, including self and mutually cyclic PHIs.
    // This is the state after the last fast iteration, at the beginning of
    // the complete original iteration, not that iteration's next state.
    S.Phi->removeIncomingValue(S.Phi->getBasicBlockIndex(Latch), false);
    S.Phi->setIncomingBlock(0, Check);
    S.Phi->setIncomingValue(0, Mapped(S.Next));
  }

  auto *Tick = PHINode::Create(Type::getInt64Ty(C), 2, "batch.tick",
                               FastHeader->begin());
  Tick->addIncoming(ConstantInt::get(Tick->getType(), 0), FastPreheader);
  IRBuilder<> B(Check);
  auto *NextTick = cast<BinaryOperator>(B.CreateAdd(
      Tick, ConstantInt::get(Tick->getType(), 1), "batch.tick.next"));
  NextTick->setHasNoUnsignedWrap();
  NextTick->setHasNoSignedWrap(Budget - 1 <= INT64_MAX);
  Tick->addIncoming(NextTick, Check);
  Value *More = B.CreateICmpULT(
      NextTick, ConstantInt::get(Tick->getType(), Budget - 1), "batch.more");
  auto *CheckBr = B.CreateCondBr(More, FastHeader, Header);
  setBatchWeights(CheckBr, Budget - 1);
  transferVersionedLoopID(FastLatch, CheckBr);

  for (BasicBlock *BB : ClonedBlocks)
    for (Instruction &I : make_early_inc_range(*BB))
      if (jeandle::isSafepointPoll(I))
        I.eraseFromParent();
  Outer->getTerminator()->replaceSuccessorWith(Header, FastPreheader);
  FastLatch->getTerminator()->replaceSuccessorWith(FastHeader, Check);
  Latch->getTerminator()->replaceSuccessorWith(Header, Outer);
}

} // namespace

PreservedAnalyses SafepointBudgetStripMining::run(Function &F,
                                                  FunctionAnalysisManager &AM) {
  uint64_t Budget = jeandle::getLoopStripMiningIter();
  if (!jeandle::isSafepointEliminationEnabled() || Budget < 2 ||
      !jeandle::isRootJavaMethodFunction(F))
    return PreservedAnalyses::all();

  jeandle::SafepointWorkBudget Work;
  unsigned CloneCost = 0;
  // Keep growth accounting across repeated pass invocations. This metadata
  // limits code size; it never substitutes for a fast-loop bound proof.
  if (MDNode *Cost = F.getMetadata(CloneCostMetadata)) {
    auto *Count = Cost->getNumOperands() == 1
                      ? mdconst::dyn_extract<ConstantInt>(Cost->getOperand(0))
                      : nullptr;
    CloneCost = Count ? std::min<uint64_t>(MaxFunctionCloneInstructions,
                                           Count->getValue().getLimitedValue())
                      : MaxFunctionCloneInstructions.getValue();
  }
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

  // Each innermost loop owns its body and dedicated exit edges. LCSSA
  // isolates values passed between siblings, and pending poll moves are
  // excluded from the coverage proof of every subsequent plan.
  struct BatchPlan {
    Loop *L;
    CallInst *Poll;
    std::optional<PollingIterationPlan> Clone;
  };
  SmallVector<BatchPlan, 4> Plans;
  for (Loop *L : LI.getLoopsInPreorder()) {
    if (!A.checkLoop(*L))
      break;
    if (DeferEmptyLoopDeletion) {
      bool Deferred = false;
      for (Loop *Ancestor = L; Ancestor; Ancestor = Ancestor->getParentLoop())
        Deferred |= A.isEmptyLoopCandidate(*Ancestor);
      if (Deferred)
        continue;
    }
    CallInst *Poll = findMovablePoll(*L, LI, DT, SE, AM, A);
    std::optional<PollingIterationPlan> Clone;
    if (!Poll)
      Clone =
          planPollingIteration(*L, A, MaxFunctionCloneInstructions - CloneCost);
    if (Work.exhausted())
      break;
    if (!Poll && !Clone)
      continue;
    if (Clone)
      CloneCost += Clone->Clone.Cost;
    A.excludePlannedPolls(*L);
    Plans.push_back({L, Poll, std::move(Clone)});
  }
  if (Plans.empty())
    return PreservedAnalyses::all();

  bool Cloned = false;
  SmallVector<BasicBlock *, 8> Headers;
  for (auto &Plan : Plans) {
    Headers.push_back(Plan.L->getHeader());
    LLVM_DEBUG(dbgs() << "  bounded-counter batch: "
                      << Plan.L->getHeader()->getName() << " in " << F.getName()
                      << "\n");
    jeandle::dropSourceTripCount(*Plan.L);
    if (Plan.Poll)
      wrapLoop(*Plan.L, *Plan.Poll, Budget);
    else {
      clonePollingIteration(*Plan.Clone, Budget,
                            AM.getResult<AssumptionAnalysis>(F));
      Cloned = true;
    }
  }
  if (Cloned)
    F.setMetadata(
        CloneCostMetadata,
        MDNode::get(F.getContext(),
                    ConstantAsMetadata::get(ConstantInt::get(
                        Type::getInt64Ty(F.getContext()), CloneCost))));

  AM.invalidate(F, PreservedAnalyses::none());
  auto &NewDT = AM.getResult<DominatorTreeAnalysis>(F);
  auto &NewLI = AM.getResult<LoopAnalysis>(F);
  SmallPtrSet<Loop *, 8> Repaired;
  for (BasicBlock *Header : Headers) {
    Loop *Top = NewLI.getLoopFor(Header)->getOutermostLoop();
    if (Repaired.insert(Top).second)
      formLCSSARecursively(*Top, NewDT, &NewLI, nullptr);
  }
  PreservedAnalyses PA;
  PA.preserve<DominatorTreeAnalysis>();
  PA.preserve<LoopAnalysis>();
  return PA;
}

namespace {
struct BatchLimit {
  Loop *L;
  jeandle::InductionExit Control;
  unsigned Trips;
  bool Increasing;
  ICmpInst *EntryGuard;
};

// For an equality exit, a unit step reaches the limit without crossing the
// end of the ordered domain if the first batch starts strictly before it.
// Every subsequent batch starts with the previous next IV, and only after
// the same comparison proved it has not yet reached the invariant limit.
bool hasOrderedBatchEntry(Loop &L, const jeandle::InductionExit &Control,
                          BasicBlock *Poll, bool Increasing,
                          ScalarEvolution &SE, DominatorTree &DT,
                          ICmpInst *&EntryGuard) {
  Loop *Outer = L.getParentLoop();
  BasicBlock *Entry = Outer->getLoopPreheader();
  if (!Entry || Outer->getHeader() != L.getLoopPreheader() ||
      Outer->getLoopLatch() != Poll || !Outer->isLoopInvariant(Control.Limit))
    return false;
  auto *Base = dyn_cast<PHINode>(
      Control.IV->getIncomingValueForBlock(Outer->getHeader()));
  if (!Base || Base->getParent() != Outer->getHeader())
    return false;
  Value *Carried = Base->getIncomingValueForBlock(Poll);
  if (auto *Phi = dyn_cast<PHINode>(Carried))
    if (Phi->getParent() == Poll && Phi->getNumIncomingValues() == 1)
      Carried = Phi->getIncomingValue(0);
  if (Carried != Control.Next)
    return false;
  Value *Start = Base->getIncomingValueForBlock(Entry);
  Instruction *At = Entry->getTerminator();
  auto Ordered = Increasing ? ICmpInst::ICMP_ULT : ICmpInst::ICMP_UGT;
  if (!isGuaranteedNotToBeUndef(Start, nullptr, At, &DT) ||
      !isGuaranteedNotToBeUndef(Control.Limit, nullptr, At, &DT)) {
    // A preceding constrained segment may supply a PHI whose definedness
    // is unknown. A direct entry comparison lets us freeze its inputs once
    // and use exactly those choices throughout the main loop.
    BasicBlock *Pred = Entry->getSinglePredecessor();
    auto *Br = Pred ? dyn_cast<BranchInst>(Pred->getTerminator()) : nullptr;
    if (!Br || !Br->isConditional() ||
        Br->getSuccessor(0) == Br->getSuccessor(1))
      return false;
    auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
    if (!Cmp || Cmp->hasSameSign() || !Cmp->hasOneUse())
      return false;
    auto P = Br->getSuccessor(0) == Entry ? Cmp->getPredicate()
                                          : Cmp->getInversePredicate();
    if (Cmp->getOperand(0) == Control.Limit && Cmp->getOperand(1) == Start)
      P = ICmpInst::getSwappedPredicate(P);
    else if (Cmp->getOperand(0) != Start || Cmp->getOperand(1) != Control.Limit)
      return false;
    if (P != Ordered && P != ICmpInst::getSignedPredicate(Ordered))
      return false;
    EntryGuard = Cmp;
    return true;
  }
  auto *Init = SE.getSCEV(Start);
  auto *End = SE.getSCEV(Control.Limit);
  return SE.isLoopEntryGuardedByCond(Outer, Ordered, Init, End) ||
         SE.isLoopEntryGuardedByCond(
             Outer, ICmpInst::getSignedPredicate(Ordered), Init, End);
}

bool getNaturalWeights(BranchInst &Exit, BasicBlock *Latch, uint64_t &More,
                       uint64_t &Finish) {
  if (hasBranchWeightOrigin(Exit) || !extractBranchWeights(Exit, More, Finish))
    return false;
  if (Exit.getSuccessor(1) == Latch)
    std::swap(More, Finish);
  return true;
}

// Between the natural exit and the backedge the budget check must be
// safe to execute even on the last iteration. Keep all other side exits.
std::optional<BatchLimit> matchBatchLimit(Loop &L, ScalarEvolution &SE,
                                          DominatorTree &DT) {
  if (!L.isInnermost() || !L.getParentLoop() || !L.isLoopSimplifyForm())
    return std::nullopt;
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Body = Latch->getSinglePredecessor();
  if (!Body || Body == Latch || Latch->hasAddressTaken() || Latch->isEHPad())
    return std::nullopt;
  auto *Tick = dyn_cast<BranchInst>(Latch->getTerminator());
  auto *Exit = dyn_cast<BranchInst>(Body->getTerminator());
  if (!Tick || !Tick->isConditional() || !Exit || !Exit->isConditional() ||
      Exit->getMetadata("loop_constrainer.loop.clone"))
    return std::nullopt;
  BasicBlock *Poll = Tick->getSuccessor(Tick->getSuccessor(0) == L.getHeader());
  if (Poll->getSinglePredecessor() != Latch || L.contains(Poll) ||
      !any_of(*Poll, jeandle::isStripMinedPoll))
    return std::nullopt;
  for (Instruction &I : drop_end(*Latch))
    if (!isa<ICmpInst, CastInst>(I) && I.getOpcode() != Instruction::Add)
      return std::nullopt;

  auto Control = jeandle::InductionExit::match(L, *Exit, Latch);
  if (!Control || (!Control->IV->getType()->isIntegerTy(32) &&
                   !Control->IV->getType()->isIntegerTy(64)))
    return std::nullopt;
  auto *Step = dyn_cast<ConstantInt>(Control->Step.Operand);
  if (!Step || (!Step->isOne() && !Step->isMinusOne()))
    return std::nullopt;
  bool Increasing = Step->isOne() != Control->Step.Subtract;
  auto Strict = Increasing ? ICmpInst::ICMP_SLT : ICmpInst::ICMP_SGT;
  ICmpInst *EntryGuard = nullptr;
  if (Control->Predicate == ICmpInst::ICMP_NE) {
    if (Control->TestsCurrent) {
      // IndVars may express the natural exit as the last relative tick.
      // Starting at zero reaches any unsigned endpoint with unit increments.
      auto *Base = dyn_cast<ConstantInt>(
          Control->IV->getIncomingValueForBlock(L.getLoopPreheader()));
      if (!Increasing || !Base || !Base->isZero())
        return std::nullopt;
    } else if (!hasOrderedBatchEntry(L, *Control, Poll, Increasing, SE, DT,
                                     EntryGuard))
      return std::nullopt;
  } else if (Control->Predicate != Strict ||
             (!Control->TestsCurrent && !Control->Next->hasNoSignedWrap()))
    return std::nullopt;
  unsigned Trips = SE.getSmallConstantTripCount(&L, Latch);
  if (Trips < 2 || Trips > INT32_MAX)
    return std::nullopt;
  // The clamp and the exit dispatch are paid even for a partial batch.
  // Use the natural exit profile, not the synthetic budget backedge, to
  // avoid that setup on short scans. A post-tested loop executes once
  // plus the number of continuations per natural exit.
  constexpr unsigned MinProfiledTrips = 16;
  uint64_t More, Finish;
  if (getNaturalWeights(*Exit, Latch, More, Finish) && Finish &&
      More / Finish < MinProfiledTrips - 1)
    return std::nullopt;
  return BatchLimit{&L, *Control, Trips, Increasing, EntryGuard};
}

// Keep the narrow Java state but let unrolling use one wide address base.
// For an increasing index, sext(first) + tick lies in [-2^31, 2^32).
// For a decreasing one, zext(first) - tick lies in the same interval.
// Within that interval a nonnegative i32 truncation has exactly the wide
// value. Other results were poison at the original zext nneg.
void widenBatchAddresses(Loop &L, PHINode *Tick, IRBuilder<> &Entry) {
  BasicBlock *Preheader = L.getLoopPreheader();
  BasicBlock *Latch = L.getLoopLatch();
  for (Instruction &I : *L.getHeader()) {
    auto *Ext = dyn_cast<ZExtInst>(&I);
    if (!Ext || !Ext->hasNonNeg() || !Ext->getSrcTy()->isIntegerTy(32) ||
        !Ext->getDestTy()->isIntegerTy(64) || !Ext->hasOneUse() ||
        !isa<GetElementPtrInst>(*Ext->user_begin()))
      continue;
    Value *Source = Ext->getOperand(0);
    Value *Offset = nullptr;
    if (auto *Add = dyn_cast<BinaryOperator>(Source)) {
      if (Add->getOpcode() != Instruction::Add)
        continue;
      Source = Add->getOperand(0);
      Offset = Add->getOperand(1);
      if (L.isLoopInvariant(Source))
        std::swap(Source, Offset);
      if (!L.isLoopInvariant(Offset) || !isGuaranteedNotToBeUndef(Offset))
        continue;
    }
    auto *IV = dyn_cast<PHINode>(Source);
    if (!IV || IV->getParent() != L.getHeader())
      continue;
    auto Step =
        jeandle::getConstantAddStep(IV->getIncomingValueForBlock(Latch), IV);
    if (!Step || (!Step->isOne() && !Step->isAllOnes()))
      continue;
    Value *Base = IV->getIncomingValueForBlock(Preheader);
    if (!isGuaranteedNotToBeUndefOrPoison(Base)) {
      Base = Entry.CreateFreeze(Base);
      IV->setIncomingValueForBlock(Preheader, Base);
    }
    // Form the modular sum before extending it. In particular the offset
    // need not have the same sign as the first array index.
    Value *First = Offset ? Entry.CreateAdd(Base, Offset) : Base;
    First = Entry.CreateIntCast(First, Ext->getType(), Step->isOne());
    IRBuilder<> B(Ext);
    Value *Position = B.CreateZExtOrTrunc(Tick, Ext->getType());
    Value *Wide = Step->isOne() ? B.CreateAdd(First, Position)
                                : B.CreateSub(First, Position);
    Ext->replaceAllUsesWith(Wide);
  }
}

void foldBatchLimit(const BatchLimit &Plan) {
  Loop &L = *Plan.L;
  BasicBlock *Preheader = L.getLoopPreheader();
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Body = Latch->getSinglePredecessor();
  auto *Tick = cast<BranchInst>(Latch->getTerminator());
  auto *Exit = cast<BranchInst>(Body->getTerminator());
  unsigned PollEdge = Tick->getSuccessor(0) == L.getHeader();
  BasicBlock *Poll = Tick->getSuccessor(PollEdge);
  BasicBlock *Done = Exit->getSuccessor(Exit->getSuccessor(0) == Latch);
  IRBuilder<> B(Preheader->getTerminator());
  const auto &Control = Plan.Control;
  Value *Base = Control.IV->getIncomingValueForBlock(Preheader);
  Value *Limit = Control.Limit;
  if (ICmpInst *Guard = Plan.EntryGuard) {
    BasicBlock *Entry = L.getParentLoop()->getLoopPreheader();
    auto *OuterIV = cast<PHINode>(Base);
    Value *Start = OuterIV->getIncomingValueForBlock(Entry);
    IRBuilder<> AtGuard(Guard);
    Value *Initial = AtGuard.CreateFreeze(Start, "batch.initial");
    Value *End = AtGuard.CreateFreeze(Limit, "batch.end");
    Guard->replaceUsesOfWith(Start, Initial);
    Guard->replaceUsesOfWith(Limit, End);
    OuterIV->setIncomingValueForBlock(Entry, Initial);
    Limit = End;
  }
  // Use a single choice on entry and at the dispatch even when speculative
  // hoisting has dropped noundef from the field load.
  if (!isGuaranteedNotToBeUndefOrPoison(Base)) {
    Base = B.CreateFreeze(Base, "batch.base");
    Control.IV->setIncomingValueForBlock(Preheader, Base);
  }
  if (!isGuaranteedNotToBeUndefOrPoison(Limit))
    Limit = B.CreateFreeze(Limit, "batch.limit");
  Type *Ty = Base->getType();
  bool Equality = Control.Predicate == ICmpInst::ICMP_NE;
  Value *Stop = Limit;
  if (!Equality) {
    // The first iteration is unconditional, even if the bound shrank
    // since the poll. A current-IV comparison counts continuations, while
    // a next-IV comparison counts visits including the first one.
    Value *First =
        Control.TestsCurrent
            ? Base
            : B.CreateAdd(Base, ConstantInt::get(Ty, Plan.Increasing ? 1 : -1));
    Stop = B.CreateBinaryIntrinsic(
        Plan.Increasing ? Intrinsic::smax : Intrinsic::smin, Limit, First);
  }
  // A nonnegative distance between ordered endpoints fits the unsigned
  // source width. Clamp before adding the extra current-IV visit.
  Value *Distance =
      Plan.Increasing ? B.CreateSub(Stop, Base) : B.CreateSub(Base, Stop);
  Value *Count = B.CreateBinaryIntrinsic(
      Intrinsic::umin, Distance,
      ConstantInt::get(Ty, Plan.Trips - Control.TestsCurrent));
  if (Control.TestsCurrent)
    Count = B.CreateAdd(Count, ConstantInt::get(Ty, 1));
  // Keep the counter relative to the batch. Its range is independent of
  // the signed domain and width of the original induction variable.
  auto *Index = PHINode::Create(Ty, 2, "batch.index", L.getHeader()->begin());
  Index->addIncoming(ConstantInt::get(Ty, 0), Preheader);
  if (Equality)
    widenBatchAddresses(L, Index, B);

  // Only a full batch with more work takes the original poll edge. Keep
  // the natural exit's live-outs and the poll's deopt state distinct.
  BasicBlock *Dispatch = BasicBlock::Create(Latch->getContext(), "batch.exit",
                                            Latch->getParent(), Poll);
  B.SetInsertPoint(Dispatch);
  Value *Checked =
      Control.TestsCurrent ? static_cast<Value *>(Control.IV) : Control.Next;
  auto *Route = B.CreateCondBr(B.CreateICmp(Control.Predicate, Checked, Limit),
                               Poll, Done);
  Done->replacePhiUsesWith(Body, Dispatch);
  Poll->replacePhiUsesWith(Latch, Dispatch);
  B.SetInsertPoint(Tick);
  Value *Next = B.CreateAdd(Index, ConstantInt::get(Ty, 1), "batch.next",
                            /*HasNUW=*/true, /*HasNSW=*/true);
  Index->addIncoming(Next, Latch);
  Tick->setCondition(PollEdge ? B.CreateICmpULT(Next, Count)
                              : B.CreateICmpUGE(Next, Count));
  Tick->setSuccessor(PollEdge, Dispatch);

  // Preserve the probability of taking both original continuation edges.
  // A synthetic N:1 weight alone would make even one-trip loops look hot.
  uint64_t More, Finish;
  if (getNaturalWeights(*Exit, Latch, More, Finish) && More <= UINT32_MAX &&
      Finish <= UINT32_MAX) {
    uint64_t Natural = Finish * Plan.Trips;
    uint64_t Weights[] = {More * (Plan.Trips - 1), More + Natural};
    if (!PollEdge)
      std::swap(Weights[0], Weights[1]);
    setFittedBranchWeights(*Tick, Weights, false, true);
    setFittedBranchWeights(*Route, {More, Natural}, false, true);
  }
  BranchInst::Create(Latch, Exit->getIterator());
  Exit->eraseFromParent();
}
} // namespace

PreservedAnalyses FoldBatchLimits::run(Function &F,
                                       FunctionAnalysisManager &AM) {
  auto &LI = AM.getResult<LoopAnalysis>(F);
  auto &SE = AM.getResult<ScalarEvolutionAnalysis>(F);
  auto &OldDT = AM.getResult<DominatorTreeAnalysis>(F);
  SmallVector<BatchLimit, 4> Plans;
  for (Loop *L : LI.getLoopsInPreorder())
    if (auto Plan = matchBatchLimit(*L, SE, OldDT))
      Plans.push_back(*Plan);
  if (Plans.empty())
    return PreservedAnalyses::all();
  for (const auto &Plan : Plans)
    foldBatchLimit(Plan);
  AM.invalidate(F, PreservedAnalyses::none());
  auto &DT = AM.getResult<DominatorTreeAnalysis>(F);
  auto &NewLI = AM.getResult<LoopAnalysis>(F);
  for (Loop *L : NewLI)
    formLCSSARecursively(*L, DT, &NewLI, nullptr);
  PreservedAnalyses PA;
  PA.preserve<DominatorTreeAnalysis>();
  PA.preserve<LoopAnalysis>();
  return PA;
}
