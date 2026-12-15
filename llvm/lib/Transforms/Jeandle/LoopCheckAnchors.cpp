//===- LoopCheckAnchors.cpp - Java loop recovery checkpoints --------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/LoopCheckAnchors.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/BlockFrequencyInfo.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/GuardUtils.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/MemorySSA.h"
#include "llvm/Analysis/MemorySSAUpdater.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/ValueHandle.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Scalar/GuardWidening.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"
#include "llvm/Transforms/Utils/Local.h"

using namespace llvm;

namespace {
constexpr StringLiteral ConditionName = "jeandle.loop.anchor.condition";
constexpr StringLiteral AnchorMD = "jeandle.loop.anchor";
constexpr StringLiteral PointMD = "jeandle.loop.widening.point";
constexpr unsigned MaxRegionalRuns = 96;
// Copies of unrolled or inlined checkpoints can each require a whole-function
// dominance scan, even when there are no loops left to absorb checks from.
constexpr unsigned MaxAnchors = 256;

bool isCondition(const Value *V) {
  auto *CI = dyn_cast<CallInst>(V);
  return CI && CI->getCalledFunction() &&
         CI->getCalledFunction()->getName() == ConditionName;
}

void remark(Function &F, StringRef Name, const Instruction *I) {
  OptimizationRemarkEmitter ORE(&F);
  ORE.emit([&]() {
    return OptimizationRemarkMissed("jeandle-loop-check-anchors", Name, I)
           << Name;
  });
}

struct Anchor {
  BranchInst *Branch;
  CallInst *Condition;
  bool Open;
  bool Point;
  unsigned Group;
};

// Only conjunctions and freezes preserve the marker's role as a permission.
// Require a unique use chain so a cloned or dropped branch cannot silently
// erase a closed boundary.
BranchInst *markerBranch(CallInst &CI) {
  Value *V = &CI;
  SmallPtrSet<Value *, 8> Seen;
  while (V->hasOneUse() && Seen.insert(V).second) {
    User *U = *V->user_begin();
    if (auto *BI = dyn_cast<BranchInst>(U))
      return BI->isConditional() ? BI : nullptr;
    auto *I = dyn_cast<Instruction>(U);
    if (!I || (I->getOpcode() != Instruction::And && !isa<FreezeInst>(I)))
      return nullptr;
    V = I;
  }
  return nullptr;
}

bool collectAnchors(Function &F, SmallVectorImpl<Anchor> &Anchors) {
  struct Group {
    unsigned ID;
    bool Open;
  };
  DenseMap<BasicBlock *, Group> Groups;
  SmallPtrSet<BranchInst *, 16> Marked;
  bool Valid = true;
  for (Instruction &I : instructions(F)) {
    if (!isCondition(&I))
      continue;
    if (Anchors.size() >= MaxAnchors) {
      remark(F, "analysis-budget", &I);
      F.addFnAttr(LoopCheckAnchorDisabled);
      return false;
    }
    auto *CI = cast<CallInst>(&I);
    BranchInst *BI = markerBranch(*CI);
    MDNode *MD = BI ? BI->getMetadata(AnchorMD) : nullptr;
    auto *Open = MD && MD->getNumOperands() == 3
                     ? mdconst::dyn_extract<ConstantInt>(MD->getOperand(0))
                     : nullptr;
    auto *Header = MD && MD->getNumOperands() == 3
                       ? mdconst::dyn_extract<ConstantInt>(MD->getOperand(1))
                       : nullptr;
    auto *Resume = MD && MD->getNumOperands() == 3
                       ? mdconst::dyn_extract<ConstantInt>(MD->getOperand(2))
                       : nullptr;
    if (!BI || !Open || !Open->getType()->isIntegerTy(1) || !Header ||
        !Header->getType()->isIntegerTy(32) || !Resume ||
        !Resume->getType()->isIntegerTy(32) ||
        !BI->getSuccessor(1)->getTerminatingDeoptimizeCall() ||
        !Marked.insert(BI).second) {
      Valid = false;
      remark(F, "anchor-marker-lost", CI);
      continue;
    }
    bool IsOpen = Open->isOne();
    auto [It, Inserted] =
        Groups.try_emplace(BI->getSuccessor(1), Group{Groups.size(), IsOpen});
    if (!Inserted && It->second.Open != IsOpen)
      Valid = false;
    Anchors.push_back(
        {BI, CI, IsOpen, BI->getMetadata(PointMD) != nullptr, It->second.ID});
  }
  for (Instruction &I : instructions(F))
    if (I.getMetadata(AnchorMD) &&
        (!isa<BranchInst>(I) || !Marked.contains(cast<BranchInst>(&I)))) {
      Valid = false;
      remark(F, "anchor-marker-lost", &I);
    }
  if (!Valid)
    F.addFnAttr(LoopCheckAnchorDisabled);
  return Valid;
}

struct Regions {
  SmallVector<SmallPtrSet<BasicBlock *, 32>, 8> Blocks;
  SmallVector<bool, 8> HasLoop;
  SmallVector<unsigned, 4> Closed;

  Regions(Function &F, ArrayRef<Anchor> Anchors, LoopInfo &LI,
          DominatorTree &DT) {
    SmallVector<SmallVector<BasicBlock *, 2>, 8> Copies;
    DenseMap<BasicBlock *, unsigned> At;
    for (const Anchor &A : Anchors) {
      if (Copies.size() <= A.Group)
        Copies.resize(A.Group + 1);
      if (A.Point)
        continue;
      if (!A.Open && Copies[A.Group].empty())
        Closed.push_back(A.Group);
      Copies[A.Group].push_back(A.Branch->getParent());
      At[A.Branch->getParent()] = A.Group;
    }
    Blocks.resize(Copies.size());
    HasLoop.resize(Copies.size(), false);
    for (Loop *L : LI.getLoopsInPreorder()) {
      SmallPtrSet<BasicBlock *, 32> Entry;
      SmallVector<BasicBlock *, 16> Work;
      for (BasicBlock *P : predecessors(L->getHeader()))
        if (!L->contains(P))
          Work.push_back(P);
      std::optional<unsigned> Owner;
      bool Valid = !Work.empty();
      while (!Work.empty() && Valid) {
        BasicBlock *BB = Work.pop_back_val();
        if (!Entry.insert(BB).second)
          continue;
        if (Entry.size() > 10000) {
          Valid = false;
          break;
        }
        Loop *Container = LI.getLoopFor(BB);
        if (Container && !Container->contains(L)) {
          Valid = false;
          break;
        }
        auto It = At.find(BB);
        if (It != At.end()) {
          unsigned G = It->second;
          bool InsideCopy = any_of(
              Copies[G], [&](BasicBlock *Copy) { return L->contains(Copy); });
          if (!InsideCopy) {
            if (Owner && *Owner != G)
              Valid = false;
            Owner = G;
            continue;
          }
        }
        if (pred_empty(BB)) {
          Valid = false;
          break;
        }
        append_range(Work, predecessors(BB));
      }
      if (Valid && Owner) {
        HasLoop[*Owner] = true;
        Blocks[*Owner].insert(Entry.begin(), Entry.end());
        Blocks[*Owner].insert(L->block_begin(), L->block_end());
      }
    }
    // Unrolled loops retain a conservative region for pruning. Closed ones
    // also use this region to keep their boundary during absorption.
    for (const Anchor &A : Anchors) {
      if (A.Point || HasLoop[A.Group])
        continue;
      Loop *Container = LI.getLoopFor(A.Branch->getParent());
      for (BasicBlock &BB : F)
        if ((!Container || Container->contains(&BB)) &&
            DT.dominates(A.Branch->getParent(), &BB))
          Blocks[A.Group].insert(&BB);
    }
  }

  bool blocked(BasicBlock *BB, const Anchor &Root) const {
    return any_of(Closed, [&](unsigned G) {
      return Blocks[G].contains(BB) &&
             !Blocks[G].contains(Root.Branch->getParent());
    });
  }
};

bool canonical(const Anchor &A) {
  Value *V = A.Branch->getCondition();
  if (!V->hasOneUse() || !A.Condition->hasOneUse())
    return false;
  if (V == A.Condition)
    return true;
  auto *BO = dyn_cast<BinaryOperator>(V);
  return BO && BO->getOpcode() == Instruction::And &&
         (BO->getOperand(0) == A.Condition || BO->getOperand(1) == A.Condition);
}

void deleteDeadMarkerUsers(CallInst &CI, MemorySSAUpdater *MSSAU) {
  SmallVector<WeakTrackingVH, 8> Dead;
  SmallVector<Value *, 8> Work{&CI};
  SmallPtrSet<Value *, 16> Seen;
  while (!Work.empty()) {
    Value *V = Work.pop_back_val();
    if (!Seen.insert(V).second)
      continue;
    for (User *U : V->users()) {
      auto *I = dyn_cast<Instruction>(U);
      if (!I || (I->getOpcode() != Instruction::And && !isa<FreezeInst>(I)))
        continue;
      Dead.push_back(I);
      Work.push_back(I);
    }
  }
  for (WeakTrackingVH &V : reverse(Dead))
    if (V)
      RecursivelyDeleteTriviallyDeadInstructions(V, nullptr, MSSAU);
}

bool lower(Function &F) {
  bool Changed = false;
  for (Instruction &I : make_early_inc_range(instructions(F))) {
    if (isCondition(&I)) {
      I.replaceAllUsesWith(ConstantInt::getTrue(F.getContext()));
      I.eraseFromParent();
      Changed = true;
    } else if (I.getMetadata(AnchorMD) || I.getMetadata(PointMD)) {
      I.setMetadata(AnchorMD, nullptr);
      I.setMetadata(PointMD, nullptr);
      Changed = true;
    }
  }
  return Changed;
}

bool useful(const BasicBlock &BB) {
  if (isExclusiveLoopCheckAnchorDeopt(BB))
    return false;
  for (const Instruction &I : BB) {
    if (isLoopCheckAnchor(I) || isCondition(&I))
      continue;
    if (isGuard(&I) || isGuardAsWidenableBranch(&I))
      return true;
    if (auto *CB = dyn_cast<CallBase>(&I)) {
      // A poll is still a replay barrier, but cannot inline a checked access.
      if (jeandle::isSafepointPoll(I) ||
          CB->getIntrinsicID() == Intrinsic::experimental_widenable_condition)
        continue;
      // Unknown calls may inline to checked accesses. Keep their checkpoints.
      return true;
    }
    if (auto *BI = dyn_cast<BranchInst>(&I))
      if (BI->isConditional() &&
          (BI->getSuccessor(0)->getTerminatingDeoptimizeCall() ||
           BI->getSuccessor(1)->getTerminatingDeoptimizeCall()))
        return true;
  }
  return false;
}

bool transparent(const Instruction &I) {
  if (auto *LI = dyn_cast<LoadInst>(&I))
    return LI->isUnordered();
  if (auto *CB = dyn_cast<CallBase>(&I)) {
    if (isCondition(CB) ||
        CB->getIntrinsicID() == Intrinsic::experimental_widenable_condition)
      return true;
    Function *Callee = CB->getCalledFunction();
    return Callee && Callee->getName() == "jeandle.arraylength" &&
           CB->onlyReadsMemory() && CB->doesNotThrow();
  }
  return !I.mayHaveSideEffects() && !I.mayReadOrWriteMemory();
}

// Scan every predecessor path, stopping at the checkpoint's successful edge.
// Cycles and paths not dominated by that edge cannot reuse its entry state.
bool stateValid(const Anchor &A, Instruction &Insert, DominatorTree &DT) {
  BasicBlockEdge Edge(A.Branch->getParent(), A.Branch->getSuccessor(0));
  if (!DT.dominates(Edge, Insert.getParent()))
    return false;
  SmallVector<std::pair<BasicBlock *, bool>, 16> Work;
  SmallPtrSet<BasicBlock *, 32> Active, Done;
  Work.push_back({Insert.getParent(), false});
  unsigned Count = 0;
  while (!Work.empty()) {
    auto [BB, Leaving] = Work.pop_back_val();
    if (Leaving) {
      Active.erase(BB);
      Done.insert(BB);
      continue;
    }
    if (BB == A.Branch->getParent() || Done.contains(BB))
      continue;
    if (++Count > 10000 || !Active.insert(BB).second || pred_empty(BB))
      return false;
    for (Instruction &I : *BB) {
      if (&I == &Insert)
        break;
      if (!transparent(I))
        return false;
    }
    Work.push_back({BB, true});
    for (BasicBlock *P : predecessors(BB))
      Work.push_back({P, false});
  }
  return true;
}

// Loop rotation puts the first trip test after the bytecode checkpoint.
// Sink an empty checkpoint onto the entering edge before exposing it to
// GuardWidening. Replaying the test must not repeat any observable effects.
bool sinkEntryAnchors(Function &F, ArrayRef<Anchor> Anchors, LoopInfo &LI,
                      DominatorTree &DT) {
  struct Move {
    const Anchor *A;
    BranchInst *Guard;
    unsigned Enter;
  };
  SmallVector<Move, 8> Moves;
  for (const Anchor &A : Anchors) {
    if (!A.Open || A.Point || A.Branch->getCondition() != A.Condition ||
        A.Condition->getNextNode() != A.Branch)
      continue;
    BasicBlock *Gate = A.Branch->getSuccessor(0);
    auto *Guard = dyn_cast<BranchInst>(Gate->getTerminator());
    if (!Guard || !Guard->isConditional() || !Gate->getSinglePredecessor() ||
        Guard->getSuccessor(0) == Guard->getSuccessor(1) ||
        Guard->getSuccessor(0)->getTerminatingDeoptimizeCall() ||
        Guard->getSuccessor(1)->getTerminatingDeoptimizeCall() ||
        !stateValid(A, *Guard, DT))
      continue;
    for (unsigned Enter : {0u, 1u}) {
      BasicBlock *Target = Guard->getSuccessor(Enter);
      if (!LI.isLoopHeader(Target) && Target->getSinglePredecessor())
        Target = Target->getSingleSuccessor();
      Loop *L = Target ? LI.getLoopFor(Target) : nullptr;
      if (L && L->getHeader() == Target && !L->contains(Gate)) {
        Moves.push_back({&A, Guard, Enter});
        break;
      }
    }
  }
  for (auto [A, Guard, Enter] : Moves) {
    BasicBlock *From = A->Branch->getParent();
    BasicBlock *Gate = Guard->getParent();
    BasicBlock *To = Guard->getSuccessor(Enter);
    auto *Entry = BasicBlock::Create(F.getContext(), "loop.enter", &F, To);
    Guard->setSuccessor(Enter, Entry);
    To->replacePhiUsesWith(Gate, Entry);
    A->Branch->getSuccessor(1)->replacePhiUsesWith(From, Entry);
    A->Condition->moveBefore(*Entry, Entry->end());
    A->Branch->moveBefore(*Entry, Entry->end());
    A->Branch->setSuccessor(0, To);
    BranchInst::Create(Gate, From);
  }
  return !Moves.empty();
}

unsigned addLengthPoints(Function &F, ArrayRef<Anchor> Anchors, Regions &R,
                         LoopInfo &LI, DominatorTree &DT) {
  SmallVector<std::pair<Instruction *, const Anchor *>, 8> Points;
  jeandle::CheckGrowthBudget Growth(F);
  // One point after the last length in each loop preheader. Existing points
  // on the entry chain make repeated absorption calls idempotent.
  for (Loop *L : LI.getLoopsInPreorder()) {
    if (Points.size() + Anchors.size() >= MaxAnchors ||
        !Growth.fits(2 * (Points.size() + 1), 0))
      break;
    BasicBlock *PH = L->getLoopPreheader();
    if (!PH)
      continue;
    CallInst *Last = nullptr;
    for (Instruction &I : *PH)
      if (auto *CI = dyn_cast<CallInst>(&I))
        if (CI->getCalledFunction() &&
            CI->getCalledFunction()->getName() == "jeandle.arraylength")
          Last = CI;
    if (!Last)
      continue;
    Instruction *Insert = Last->getNextNode();
    const Anchor *Best = nullptr;
    for (const Anchor &A : Anchors) {
      if (!A.Open || A.Point || !R.HasLoop[A.Group] ||
          !R.Blocks[A.Group].contains(PH) || R.blocked(PH, A) ||
          !DT.dominates(A.Branch, Insert) || !stateValid(A, *Insert, DT))
        continue;
      if (!Best || DT.dominates(Best->Branch, A.Branch))
        Best = &A;
    }
    if (!Best) {
      remark(F, "no-recovery-anchor", Last);
      continue;
    }
    bool Exists = any_of(Anchors, [&](const Anchor &A) {
      return A.Point && A.Group == Best->Group &&
             DT.dominates(Last, A.Branch) &&
             DT.dominates(A.Branch->getParent(), L->getHeader());
    });
    if (Exists)
      continue;
    // Reuse the deopt block only when it has no PHIs. Its bundle operands
    // already dominate the original checkpoint and therefore this point.
    BasicBlock *Fail = Best->Branch->getSuccessor(1);
    if (!Fail->phis().empty()) {
      remark(F, "no-recovery-anchor", Last);
      continue;
    }
    Points.emplace_back(Insert, Best);
  }
  // Preheaders are distinct, and each new edge ends in a PHI-free deopt.
  // No new path reaches another insertion point. Finish all dominance and
  // state queries before the first split, then rebuild regions once.
  for (auto [Insert, Best] : Points) {
    BasicBlock *PH = Insert->getParent();
    BasicBlock *Tail = SplitBlock(PH, Insert);
    PH->getTerminator()->eraseFromParent();
    IRBuilder<> B(PH);
    auto *CI = B.CreateCall(Best->Condition->getCalledFunction());
    auto *BI = B.CreateCondBr(CI, Tail, Best->Branch->getSuccessor(1));
    BI->setMetadata(AnchorMD, Best->Branch->getMetadata(AnchorMD));
    BI->setMetadata(PointMD, MDNode::get(F.getContext(), {}));
  }
  return Points.size();
}
} // namespace

bool llvm::isLoopCheckAnchor(const Instruction &I) {
  return I.getMetadata(AnchorMD) != nullptr;
}

bool llvm::isExclusiveLoopCheckAnchorDeopt(const BasicBlock &BB) {
  if (!BB.getTerminatingDeoptimizeCall() || pred_empty(&BB))
    return false;
  return all_of(predecessors(&BB), [&](const BasicBlock *P) {
    auto *BI = dyn_cast<BranchInst>(P->getTerminator());
    return BI && BI->isConditional() && isLoopCheckAnchor(*BI) &&
           BI->getSuccessor(1) == &BB;
  });
}

unsigned llvm::countLoopCheckAnchorScaffolding(const Function &F) {
  unsigned Count = 0;
  for (const BasicBlock &BB : F) {
    if (isExclusiveLoopCheckAnchorDeopt(BB)) {
      Count += BB.size();
      continue;
    }
    for (const Instruction &I : BB)
      Count += isCondition(&I) || isLoopCheckAnchor(I);
  }
  return Count;
}

PreservedAnalyses LowerLoopCheckAnchors::run(Function &F,
                                             FunctionAnalysisManager &AM) {
  return lower(F) ? PreservedAnalyses::none() : PreservedAnalyses::all();
}

PreservedAnalyses LoopCheckAnchorMaintenance::run(Function &F,
                                                  FunctionAnalysisManager &AM) {
  SmallVector<Anchor, 16> Anchors;
  if (!collectAnchors(F, Anchors) ||
      F.hasFnAttribute(LoopCheckAnchorDisabled)) {
    lower(F);
    return PreservedAnalyses::none();
  }
  if (Anchors.empty())
    return PreservedAnalyses::all();
  auto &LI = AM.getResult<LoopAnalysis>(F);
  auto &DT = AM.getResult<DominatorTreeAnalysis>(F);
  Regions R(F, Anchors, LI, DT);
  bool Changed = false;
  for (Anchor &A : Anchors) {
    // A real absorbed condition is never discarded as synthetic scaffolding.
    if (A.Branch->getCondition() != A.Condition)
      continue;
    SmallPtrSet<BasicBlock *, 32> OutsideRegion;
    bool BuiltExclusions = false;
    bool HasCandidate =
        R.Blocks[A.Group].empty() ||
        any_of(R.Blocks[A.Group], [&](BasicBlock *BB) {
          if (!useful(*BB))
            return false;
          bool IsCopyBlock = any_of(Anchors, [&](const Anchor &Copy) {
            return Copy.Group == A.Group && Copy.Branch->getParent() == BB;
          });
          if (!IsCopyBlock)
            return true;
          // A prefix before one copy can follow another copy,
          // or an earlier execution of the same copy. Exclude
          // it only if no checkpoint can reach it in the region.
          if (!BuiltExclusions) {
            for (BasicBlock &Block : F)
              if (!R.Blocks[A.Group].contains(&Block))
                OutsideRegion.insert(&Block);
            BuiltExclusions = true;
          }
          return any_of(Anchors, [&](const Anchor &Copy) {
            return Copy.Group == A.Group &&
                   isPotentiallyReachable(Copy.Branch->getSuccessor(0), BB,
                                          &OutsideRegion, &DT, &LI);
          });
        });
    if (HasCandidate &&
        hasConditionalVirtualState(
            *A.Branch->getSuccessor(1)->getTerminatingDeoptimizeCall())) {
      remark(F, "conditional-virtual-state", A.Branch);
      F.addFnAttr(LoopCheckAnchorDisabled);
      lower(F);
      return PreservedAnalyses::none();
    }
    if (HasCandidate) {
      if (!A.Open)
        remark(F, "anchor-kept-boundary", A.Branch);
      continue;
    }
    remark(F, "anchor-pruned-no-candidates", A.Branch);
    A.Condition->replaceAllUsesWith(ConstantInt::getTrue(F.getContext()));
    A.Condition->eraseFromParent();
    A.Branch->setMetadata(AnchorMD, nullptr);
    A.Branch->setMetadata(PointMD, nullptr);
    Changed = true;
  }
  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}

PreservedAnalyses LoopCheckAnchorAbsorption::run(Function &F,
                                                 FunctionAnalysisManager &AM) {
  SmallVector<Anchor, 16> Anchors;
  if (!collectAnchors(F, Anchors) ||
      F.hasFnAttribute(LoopCheckAnchorDisabled)) {
    lower(F);
    AM.invalidate(F, PreservedAnalyses::none());
    if (RunLegacyGW)
      GuardWideningPass().run(F, AM);
    return PreservedAnalyses::none();
  }
  if (Anchors.empty()) {
    if (RunLegacyGW)
      return GuardWideningPass().run(F, AM);
    return PreservedAnalyses::all();
  }
  if (any_of(instructions(F), [](Instruction &I) { return isGuard(&I); })) {
    remark(F, "unsupported-intrinsic-guard", Anchors.front().Branch);
    if (RunLegacyGW)
      return GuardWideningPass().run(F, AM);
    return PreservedAnalyses::all();
  }
  bool Moved = sinkEntryAnchors(F, Anchors, AM.getResult<LoopAnalysis>(F),
                                AM.getResult<DominatorTreeAnalysis>(F));
  if (Moved)
    AM.invalidate(F, PreservedAnalyses::none());
  auto &LI = AM.getResult<LoopAnalysis>(F);
  auto &InitialDT = AM.getResult<DominatorTreeAnalysis>(F);
  Regions R(F, Anchors, LI, InitialDT);
  unsigned Added = 0;
  if (AddLengthPoints && Anchors.size() < MaxAnchors) {
    Added = addLengthPoints(F, Anchors, R, LI, InitialDT);
    if (Added) {
      AM.invalidate(F, PreservedAnalyses::none());
      Anchors.clear();
      if (!collectAnchors(F, Anchors)) {
        lower(F);
        return PreservedAnalyses::none();
      }
    }
  }
  bool Changed = Moved || Added != 0;
  auto &DT = AM.getResult<DominatorTreeAnalysis>(F);
  if (Added)
    R = Regions(F, Anchors, AM.getResult<LoopAnalysis>(F), DT);
  llvm::stable_sort(Anchors, [&](const Anchor &A, const Anchor &B) {
    auto *AN = DT.getNode(A.Branch->getParent());
    auto *BN = DT.getNode(B.Branch->getParent());
    return (AN ? AN->getLevel() : ~0U) < (BN ? BN->getLevel() : ~0U);
  });
  bool Profiled = any_of(F, [](BasicBlock &BB) {
    auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
    return BI && BI->isConditional() && BI->getMetadata(LLVMContext::MD_prof) &&
           !BI->getSuccessor(0)->getTerminatingDeoptimizeCall() &&
           !BI->getSuccessor(1)->getTerminatingDeoptimizeCall();
  });
  BlockFrequencyInfo *BFI =
      Profiled ? &AM.getResult<BlockFrequencyAnalysis>(F) : nullptr;
  unsigned LocalRuns = 0, WideningRuns = 0, FoldedGuards = 0;
  unsigned &Runs = RegionalRuns ? *RegionalRuns : LocalRuns;
  SmallPtrSet<BasicBlock *, 16> Processed;
  for (Anchor &Root : Anchors) {
    if (!DT.isReachableFromEntry(Root.Branch->getParent()) || !Root.Open ||
        Root.Point || !Processed.insert(Root.Branch->getSuccessor(1)).second)
      continue;
    if (!R.HasLoop[Root.Group]) {
      remark(F, "no-owned-loop", Root.Branch);
      continue;
    }
    // Charge the search even when no visible guard survives in this round.
    if (Runs >= MaxRegionalRuns) {
      remark(F, "analysis-budget", Root.Branch);
      break;
    }
    ++Runs;
    auto Visible = [&](BasicBlock *BB) {
      return R.Blocks[Root.Group].contains(BB) && !R.blocked(BB, Root);
    };
    auto Profitable = [&](BasicBlock *BB) {
      return !BFI || BFI->getBlockFreq(BB) >=
                         BFI->getBlockFreq(Root.Branch->getParent());
    };
    SmallVector<BranchInst *, 8> Candidates;
    for (BasicBlock *BB : R.Blocks[Root.Group]) {
      auto *BI = dyn_cast<BranchInst>(BB->getTerminator());
      if (!BI || !isGuardAsWidenableBranch(BI) || R.blocked(BB, Root))
        continue;
      if (Profitable(BB))
        Candidates.push_back(BI);
      else
        remark(F, "profitability", BI);
    }
    if (Candidates.empty())
      continue;
    SmallVector<std::pair<BranchInst *, WeakTrackingVH>, 16> Hidden;
    SmallPtrSet<Value *, 8> Implicit;
    for (BasicBlock &BB : F) {
      auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
      Value *Cond, *WC;
      BasicBlock *Pass, *Fail;
      if (!BI || !parseWidenableBranch(BI, Cond, WC, Pass, Fail))
        continue;
      if (Visible(&BB) && Profitable(&BB)) {
        auto *Deopt = Fail->getTerminatingDeoptimizeCall();
        if (isa<ICmpInst>(Cond) && Deopt &&
            Deopt->hasFnAttr(jeandle::Metadata::ImplicitNullCheck))
          Implicit.insert(Cond);
        continue;
      }
      Hidden.push_back({BI, BI->getCondition()});
      BI->setCondition(Cond);
    }
    struct Exposed {
      BranchInst *Branch;
      WeakTrackingVH Call;
      WeakTrackingVH OldCondition;
      Function *Callee;
    };
    SmallVector<Exposed, 16> ExposedAnchors;
    auto *WCDecl = Intrinsic::getOrInsertDeclaration(
        F.getParent(), Intrinsic::experimental_widenable_condition);
    for (Anchor &A : Anchors) {
      if (!A.Open || (!A.Point && !R.HasLoop[A.Group]) ||
          !Visible(A.Branch->getParent()))
        continue;
      // An empty anchor is just a destination. Once it carries a guard,
      // exposing it to an outer region can speculate that guard again.
      if (A.Branch->getCondition() != A.Condition &&
          !Profitable(A.Branch->getParent())) {
        remark(F, "profitability", A.Branch);
        continue;
      }
      if (!canonical(A)) {
        remark(F, "anchor-shape", A.Branch);
        continue;
      }
      ExposedAnchors.push_back({A.Branch, A.Condition, A.Branch->getCondition(),
                                A.Condition->getCalledFunction()});
      A.Condition->setCalledFunction(WCDecl);
      if (A.Branch->getMetadata(LLVMContext::MD_make_implicit)) {
        SmallVector<Value *, 4> Checks;
        parseWidenableGuard(A.Branch, Checks);
        Implicit.insert(Checks.begin(), Checks.end());
      }
    }
    ++WideningRuns;
    auto PA = GuardWideningPass().run(F, AM);
    for (BranchInst *BI : Candidates)
      FoldedGuards +=
          BI->getCondition() == ConstantInt::getTrue(F.getContext());
    auto *MSSAResult = AM.getCachedResult<MemorySSAAnalysis>(F);
    std::unique_ptr<MemorySSAUpdater> MSSAU;
    if (MSSAResult)
      MSSAU = std::make_unique<MemorySSAUpdater>(&MSSAResult->getMSSA());
    for (Exposed &E : ExposedAnchors) {
      if (!E.Call)
        continue;
      auto *CI = cast<CallInst>(E.Call);
      // Every absorbed comparison must carry implicit-check permission,
      // including those added to an existing predicate in a later round.
      // The checkpoint keeps its own recovery state and BCI.
      if (!Implicit.empty() ||
          E.Branch->getMetadata(LLVMContext::MD_make_implicit)) {
        SmallVector<Value *, 4> Checks;
        if (isWidenableBranch(E.Branch))
          parseWidenableGuard(E.Branch, Checks);
        llvm::erase(Checks, ConstantInt::getTrue(F.getContext()));
        bool Allowed = !Checks.empty() && all_of(Checks, [&](Value *Check) {
          return Implicit.contains(Check);
        });
        E.Branch->setMetadata(LLVMContext::MD_make_implicit,
                              Allowed ? MDNode::get(F.getContext(), {})
                                      : nullptr);
      }
      CI->setCalledFunction(E.Callee);
      if (E.Branch->getCondition() == ConstantInt::getTrue(F.getContext())) {
        E.Branch->setCondition(CI);
        deleteDeadMarkerUsers(*CI, MSSAU.get());
        if (E.OldCondition && E.OldCondition != CI)
          RecursivelyDeleteTriviallyDeadInstructions(E.OldCondition, nullptr,
                                                     MSSAU.get());
      }
    }
    for (auto &[BI, Condition] : Hidden)
      BI->setCondition(Condition);
    // The temporary forms have identical memory effects. GuardWidening and
    // dead-condition cleanup update MemorySSA; CFG analyses remain unchanged.
    AM.invalidate(F, PA);
    Changed |= !PA.areAllPreserved();
  }
  OptimizationRemarkEmitter ORE(&F);
  ORE.emit([&] {
    return OptimizationRemarkAnalysis("jeandle-loop-check-anchors", "Regions",
                                      &F)
           << "anchors=" << ore::NV("Anchors", Anchors.size() - Added)
           << ", points=" << ore::NV("Points", Added)
           << ", region-rebuilds=" << ore::NV("Rebuilds", unsigned(Added != 0))
           << ", widening-runs=" << ore::NV("WideningRuns", WideningRuns)
           << ", folded-guards=" << ore::NV("FoldedGuards", FoldedGuards);
  });
  if (RunLegacyGW) {
    auto PA = GuardWideningPass().run(F, AM);
    AM.invalidate(F, PA);
    Changed |= !PA.areAllPreserved();
  }
  if (!Changed)
    return PreservedAnalyses::all();
  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>();
  PA.preserve<MemorySSAAnalysis>();
  return PA;
}
