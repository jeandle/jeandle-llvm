//===- PrePEAAllocationUnrollHints.cpp - Allocation hints ----------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/PrePEAAllocationUnrollHints.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/CodeMetrics.h"
#include "llvm/Analysis/Jeandle/PartialEscapeUtils.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/TargetTransformInfo.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Metadata.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/IR/ValueHandle.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/Transforms/Jeandle/LoopCheckAnchors.h"
#include "llvm/Transforms/Scalar/LoopUnrollPass.h"
#include "llvm/Transforms/Utils/LoopUtils.h"
#include "llvm/Transforms/Utils/UnrollLoop.h"

namespace llvm::jeandle {

struct PrePEAUnrollBudget {
  uint64_t Cost = PrePEAFullUnrollFunctionBudget;
  uint64_t Instructions = 4096;
  uint64_t StateOperands = 16384;
  bool IsRetry = false;
  SmallVector<WeakVH, 4> ProfiledHeaders;
};

// Trip-count cap for the pre-PEA full-unroll pass. Aligned with
// -jeandle-pea-max-array-length (default 128): loops bounded by a
// virtualizable array's length should fully unroll so PEA sees
// straight-line, constant-offset element accesses.
static cl::opt<unsigned> JeandlePrePEAFullUnrollMaxCount(
    "jeandle-pre-pea-full-unroll-max-count", cl::init(128), cl::Hidden,
    cl::desc("Pre-PEA: max trip count eligible for full unrolling in the "
             "high-tier cluster. Default 128, matching "
             "-jeandle-pea-max-array-length."));

unsigned getPrePEAFullUnrollMaxCount() {
  return JeandlePrePEAFullUnrollMaxCount;
}

// Array scalar replacement can remove memory traffic exposed by unrolling.
// The standard unroller retains ownership of legality and transformation.
PreservedAnalyses
PrePEAAllocationUnrollHints::run(Function &F, FunctionAnalysisManager &FAM) {
  PrePEAUnrollBudget LocalBudget;
  PrePEAUnrollBudget &Remaining = Budget ? *Budget : LocalBudget;
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
  auto &TTI = FAM.getResult<TargetIRAnalysis>(F);
  auto &AC = FAM.getResult<AssumptionAnalysis>(F);
  auto &ORE = FAM.getResult<OptimizationRemarkEmitterAnalysis>(F);
  bool Changed = false;
  for (Loop *L : LI.getLoopsInPreorder()) {
    // Inner-loop expansion changes the cost of enclosing loops. Only hint
    // innermost loops so the function budget measures the IR being copied.
    if (!L->isInnermost() || hasUnrollTransformation(L) != TM_Unspecified)
      continue;
    // Record only loops without pre-existing hints. A full expansion can
    // delete the header before the last round of the unroller.
    if (Budget && !Remaining.IsRetry && F.hasProfileData() && !L->getLoopID() &&
        getLoopEstimatedTripCount(L))
      Remaining.ProfiledHeaders.emplace_back(L->getHeader());
    unsigned Count = 0;
    SmallVector<BasicBlock *, 4> Exits;
    L->getExitingBlocks(Exits);
    for (BasicBlock *Exit : Exits)
      if (unsigned ExitCount = SE.getSmallConstantTripCount(L, Exit))
        if (!Count || ExitCount < Count)
          Count = ExitCount;
    if (Count < 2 || Count > JeandlePrePEAFullUnrollMaxCount)
      continue;

    bool HasArrayAccess = false;
    for (BasicBlock *BB : L->blocks()) {
      for (Instruction &I : *BB) {
        Value *Pointer = nullptr;
        if (auto *Load = dyn_cast<LoadInst>(&I))
          Pointer = Load->getPointerOperand();
        else if (auto *Store = dyn_cast<StoreInst>(&I))
          Pointer = Store->getPointerOperand();
        if (!Pointer)
          continue;
        auto *Allocation = dyn_cast<CallBase>(getUnderlyingObject(Pointer));
        if (!Allocation || L->contains(Allocation))
          continue;
        auto *Length = dyn_cast_or_null<ConstantInt>(
            pea::getJeandleNewArrayLength(Allocation));
        if (Length && !Length->isNegative() &&
            Length->getValue().ule(JeandlePrePEAFullUnrollMaxCount)) {
          HasArrayAccess = true;
          break;
        }
      }
      if (HasArrayAccess)
        break;
    }

    auto UP = gatherUnrollingPreferences(
        L, SE, TTI, nullptr, nullptr, ORE, /*OptLevel=*/3, std::nullopt,
        std::nullopt, /*UserAllowPartial=*/false, /*UserRuntime=*/false,
        /*UserUpperBound=*/false, JeandlePrePEAFullUnrollMaxCount);
    SmallPtrSet<const Value *, 32> EphemeralValues;
    CodeMetrics::collectEphemeralValues(L, &AC, EphemeralValues);
    UnrollCostEstimator Cost(L, TTI, EphemeralValues, UP.BEInsns);
    if (!UP.Threshold || Count > UP.FullUnrollMaxCount || !Cost.canUnroll() ||
        Cost.NumInlineCandidates || Cost.getRolledLoopSize() < UP.BEInsns)
      continue;
    uint64_t UnrolledCost = Cost.getUnrolledLoopSize(UP, Count);
    if (UnrolledCost <= UP.Threshold ||
        UnrolledCost > PrePEAFullUnrollLoopBudget ||
        UnrolledCost > Remaining.Cost)
      continue;
    bool MarkerPolicy = false;
    SmallPtrSet<const Value *, 32> WithoutMarkers(EphemeralValues);
    for (BasicBlock *BB : L->blocks()) {
      auto *BI = dyn_cast<BranchInst>(BB->getTerminator());
      if (!BI || !isLoopCheckAnchor(*BI))
        continue;
      auto *CI = dyn_cast<CallInst>(BI->getCondition());
      if (!CI || !CI->getCalledFunction() ||
          CI->getCalledFunction()->getName() != "jeandle.loop.anchor.condition")
        continue;
      WithoutMarkers.insert(CI);
      WithoutMarkers.insert(BI);
      MarkerPolicy = true;
    }
    if (MarkerPolicy) {
      UnrollCostEstimator Stripped(L, TTI, WithoutMarkers, UP.BEInsns);
      MarkerPolicy = Stripped.canUnroll() && !Stripped.NumInlineCandidates &&
                     Stripped.getUnrolledLoopSize(UP, Count) <= UP.Threshold;
    }
    if (!HasArrayAccess && !MarkerPolicy)
      continue;
    uint64_t AddedIR = 0, AddedState = 0;
    // The first allocation pass has its own scalar replacement policy.
    // An anchor anywhere in the function can trigger additional rounds.
    // Charge every hint in those rounds, including newly exposed arrays.
    bool AnchorHint = Remaining.IsRetry || !HasArrayAccess;
    if (AnchorHint) {
      SmallVector<BasicBlock *, 8> ExitBlocks;
      L->getExitBlocks(ExitBlocks);
      // UnrollLoop clones the loop's blocks and extends existing exit PHIs.
      // Exit bodies, including their deopt calls, remain shared.
      for (BasicBlock *BB : L->blocks()) {
        AddedIR += BB->size();
        for (Instruction &I : *BB)
          if (auto *CB = dyn_cast<CallBase>(&I))
            AddedState += CB->getNumTotalBundleOperands();
      }
      AddedIR *= Count - 1;
      AddedState *= Count - 1;
      // Reserve exit splitting for every copy and an LCSSA repair for each
      // value escaping through each exit. Internal predecessor edges do not
      // themselves require additional instructions in a full expansion.
      unsigned ExitEdges = 0, EscapingValues = 0;
      for (BasicBlock *BB : L->blocks()) {
        for (BasicBlock *Succ : successors(BB))
          ExitEdges += !L->contains(Succ);
        for (Instruction &I : *BB)
          EscapingValues += any_of(I.users(), [&](User *U) {
            auto *Use = dyn_cast<Instruction>(U);
            return Use && !L->contains(Use);
          });
      }
      AddedIR += uint64_t(ExitEdges) * Count +
                 uint64_t(EscapingValues) * ExitBlocks.size();
      if (AddedIR > 1024 || AddedIR > Remaining.Instructions ||
          AddedState > 4096 || AddedState > Remaining.StateOperands) {
        ORE.emit([&]() {
          return OptimizationRemarkMissed("pre-pea-allocation-unroll-hints",
                                          "MarkerGrowth", L->getStartLoc(),
                                          L->getHeader())
                 << "marker full-unroll exceeds IR or deopt-state budget";
        });
        continue;
      }
    }
    SmallVector<llvm::Metadata *, 8> LoopMetadata(1);
    if (MDNode *LoopID = L->getLoopID())
      for (unsigned I = 1; I < LoopID->getNumOperands(); ++I)
        LoopMetadata.push_back(LoopID->getOperand(I));
    LoopMetadata.push_back(
        MDNode::get(F.getContext(),
                    MDString::get(F.getContext(), "llvm.loop.unroll.full")));
    if (AnchorHint)
      LoopMetadata.push_back(MDNode::get(
          F.getContext(),
          MDString::get(F.getContext(), "jeandle.loop.anchor.unroll-hint")));
    MDNode *LoopID = MDNode::getDistinct(F.getContext(), LoopMetadata);
    LoopID->replaceOperandWith(0, LoopID);
    L->setLoopID(LoopID);
    Remaining.Cost -= UnrolledCost;
    Remaining.Instructions -= AddedIR;
    Remaining.StateOperands -= AddedState;
    Changed = true;
  }
  if (!Changed)
    return PreservedAnalyses::all();
  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>();
  PA.preserve<ScalarEvolutionAnalysis>();
  return PA;
}

PreservedAnalyses PrePEAFullUnroll::run(Function &F,
                                        FunctionAnalysisManager &FAM) {
  PrePEAUnrollBudget Budget;
  PreservedAnalyses Result = PreservedAnalyses::all();
  unsigned PreviousLoops =
      FAM.getResult<LoopAnalysis>(F).getLoopsInPreorder().size();
  if (PreviousLoops &&
      foldProfiledLoopRangeChecks(F, FAM, getPrePEAFullUnrollMaxCount())) {
    Result = PreservedAnalyses::none();
    Result.preserveSet<CFGAnalyses>();
    FAM.invalidate(F, Result);
  }
  for (;;) {
    FunctionPassManager PM;
    PM.addPass(PrePEAAllocationUnrollHints(&Budget));
    PM.addPass(LoopUnrollPass(
        LoopUnrollOptions(/*OptLevel=*/3)
            .setPartial(false)
            .setRuntime(false)
            .setUpperBound(false)
            .setFullUnrollMaxCount(getPrePEAFullUnrollMaxCount())));
    PM.addPass(PrePEAAnchorUnrollHintCleanup());
    Result.intersect(PM.run(F, FAM));
    // Another estimate is useful only when an inner loop disappeared and
    // opaque markers remain. The decreasing loop count bounds the work.
    unsigned Loops = FAM.getResult<LoopAnalysis>(F).getLoopsInPreorder().size();
    bool HasMarker = any_of(F, [](BasicBlock &BB) {
      return isLoopCheckAnchor(*BB.getTerminator());
    });
    if (!HasMarker || Loops >= PreviousLoops || !Loops)
      break;
    PreviousLoops = Loops;
    Budget.IsRetry = true;
  }
  // The mean trip count does not predict the remaining work conditional
  // on reaching the residual loop. Preserve the peeled prefix and its
  // zero residual estimate (to avoid re-peeling), but let O3 cost the
  // remaining array traversal after range checks and polls have moved.
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  for (Value *V : Budget.ProfiledHeaders) {
    if (!V)
      continue;
    Loop *L = LI.getLoopFor(cast<BasicBlock>(V));
    if (!L || L->getHeader() != V || !L->isInnermost() || !L->getLoopLatch() ||
        !findOptionMDForLoop(L, "llvm.loop.peeled.count") ||
        getOptionalIntLoopAttribute(L, LLVMLoopEstimatedTripCount) != 0 ||
        !findOptionMDForLoop(L, "llvm.loop.unroll.disable"))
      continue;
    if (!any_of(L->blocks(), [](BasicBlock *BB) {
          return any_of(*BB, [](Instruction &I) {
            return I.getMetadata("jeandle.array.access");
          });
        }))
      continue;
    L->setLoopID(makePostTransformationMetadata(
        F.getContext(), L->getLoopID(), {"llvm.loop.unroll.disable"}, {}));
    L->getLoopLatch()->getTerminator()->setMetadata(LLVMContext::MD_prof,
                                                    nullptr);
    PreservedAnalyses PA;
    PA.preserveSet<CFGAnalyses>();
    Result.intersect(PA);
  }
  return Result;
}

// A refused one-time hint must not change the later general O3 policy.
PreservedAnalyses
PrePEAAnchorUnrollHintCleanup::run(Function &F, FunctionAnalysisManager &FAM) {
  bool Changed = false;
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  for (Loop *L : LI.getLoopsInPreorder()) {
    MDNode *ID = L->getLoopID();
    if (!ID || !findOptionMDForLoop(L, "jeandle.loop.anchor.unroll-hint"))
      continue;
    SmallVector<llvm::Metadata *, 8> Ops(1);
    for (unsigned I = 1; I < ID->getNumOperands(); ++I) {
      auto *Node = dyn_cast<MDNode>(ID->getOperand(I));
      auto *Name = Node && Node->getNumOperands()
                       ? dyn_cast<MDString>(Node->getOperand(0))
                       : nullptr;
      if (Name && (Name->getString() == "llvm.loop.unroll.full" ||
                   Name->getString() == "jeandle.loop.anchor.unroll-hint"))
        continue;
      Ops.push_back(ID->getOperand(I));
    }
    MDNode *Restored = MDNode::getDistinct(F.getContext(), Ops);
    Restored->replaceOperandWith(0, Restored);
    L->setLoopID(Restored);
    Changed = true;
  }
  if (!Changed)
    return PreservedAnalyses::all();
  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>();
  PA.preserve<ScalarEvolutionAnalysis>();
  return PA;
}
} // namespace llvm::jeandle
