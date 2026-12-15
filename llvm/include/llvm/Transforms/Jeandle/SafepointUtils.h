//===- SafepointUtils.h - Jeandle safepoint utilities ---------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_TRANSFORMS_JEANDLE_SAFEPOINTUTILS_H
#define LLVM_TRANSFORMS_JEANDLE_SAFEPOINTUTILS_H

#include "llvm/ADT/APInt.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include <cstdint>
#include <optional>

namespace llvm {

class Function;
class BasicBlock;
class Instruction;
class CallInst;
class ConstantRange;
class LoadInst;
class Loop;
class LoopInfo;
class MemorySSA;
class PHINode;
class SCEV;
class SCEVAddRecExpr;
class ScalarEvolution;
class Value;
class DominatorTree;
class LazyValueInfo;

namespace jeandle {

bool isSafepointPoll(const Instruction &I);
// Return the poll-word load only when the armed edge services requests.
const LoadInst *getLoweredSafepointPoll(const BasicBlock &BB);
bool isSafepoint(const Instruction &I);
bool isGuaranteedSafepointCall(const Instruction &I);

// The source poll and the continuing backedge observe the same memory state.
bool canRelocateSafepointPoll(CallInst &Poll, Loop &L, MemorySSA &MSSA);

uint64_t getLoopStripMiningIter();
// Maximum iterations of the int-sized inner loop of a Java long counted loop.
uint64_t getLongCountedLoopIterations(const APInt &Step);
bool isSafepointEliminationEnabled();
bool isStripMiningEnabled();
bool isInclusiveLoopVersioningEnabled();

bool backedgeCountProvablyLessThan(Loop &L, uint64_t ExclusiveLimit,
                                   ScalarEvolution &SE);

bool loopWithinPollBudget(Loop &L, ScalarEvolution &SE);

using RequiredPolls = SmallPtrSet<CallInst *, 8>;

// A function-pass invocation owns the budget; CFG mutations discard the
// epoch-local caches without replenishing the total work allowance.
class SafepointWorkBudget {
  uint64_t Remaining;
  bool Exhausted = false;

public:
  SafepointWorkBudget();
  bool spend(uint64_t Work = 1);
  bool checkDepth(Loop &L);
  bool exhausted() const { return Exhausted; }
};

// Capture every dedicated exit input before cloning, including repeated
// edges from a switch. Both guard versioning and polling batches use this
// plan to bound growth and repair LCSSA without rescanning shared exits.
struct SafepointClonePlan {
  struct ExitIncoming {
    PHINode *Phi;
    BasicBlock *ExitingBB;
    Value *IncomingValue;
  };
  unsigned Cost;
  SmallVector<ExitIncoming, 8> ExitPhiIncomings;
};

std::optional<SafepointClonePlan> planSafepointClone(Loop &L, unsigned Budget,
                                                     SafepointWorkBudget &Work);

class SafepointLoopAnalysis {
  struct Coverage {
    bool Calls = false;
    bool Covered = false;
  };
  DenseMap<Loop *, Coverage> CoverageCache;
  DenseMap<Loop *, bool> ShortLoopCache;
  SmallPtrSet<Loop *, 4> LongNests;
  DenseMap<Loop *, bool> EmptyCache;
  DenseMap<Loop *, uint64_t> NestWorkCache;
  RequiredPolls PendingPolls;
  LazyValueInfo *LoweredLVI;
  bool batchBaseInRange(Value *Base, const ConstantRange &Allowed,
                        Instruction *At, unsigned Depth = 1);
  bool isNativeIntrinsicLoop(const Loop &L) const;
  uint64_t getBoundedNestWork(Loop &L);
  Coverage &getCoverage(Loop &L);

public:
  LoopInfo &LI;
  DominatorTree &DT;
  ScalarEvolution &SE;
  SafepointWorkBudget &Work;
  SafepointLoopAnalysis(LoopInfo &LI, DominatorTree &DT, ScalarEvolution &SE,
                        SafepointWorkBudget &Work,
                        LazyValueInfo *LoweredLVI = nullptr)
      : LoweredLVI(LoweredLVI), LI(LI), DT(DT), SE(SE), Work(Work) {}
  bool checkLoop(Loop &L);
  bool hasCoverage(Loop &L, bool CallsOnly = false);
  // Numerical exemptions and all-path coverage use the current loop shape.
  bool isExempt(Loop &L);
  bool excludesBatchValue(Value *Base, const APInt &Bad, Instruction *At);
  // A post-tested batch must advance by at least one and at most Budget.
  bool hasBoundedPostTestedLimit(Value *Base, Value *End, Instruction *At,
                                 uint64_t Budget);
  bool hasBoundedBatchTripCount(Loop &L, uint64_t TripLimit);
  // Recover the signed batch base when all prologue paths advance from it.
  Value *getWidenedBatchBase(PHINode &Start);
  // After lowering, native scans do not add a Java nesting level.
  bool isInnermostJavaLoop(Loop &L) const;
  const char *getCountedSourceTag(Loop &L) const;
  bool hasIndependentCoverage(Loop &L, const RequiredPolls &Excluded);
  // Ancestor proofs must not depend on a poll another plan will move.
  void excludePlannedPolls(Loop &L);
  // Grow a whole-tree retention plan without changing the IR. Failure makes
  // the entire deletion plan unusable, including earlier successful loops.
  bool retainPolls(Loop &L, RequiredPolls &Retained);
  bool isEmptyLoopCandidate(Loop &L);
};

// Drop only the source trip estimate, preserving other loop directives.
void dropSourceTripCount(Loop &L);

// Polls selected on ancestor backedge paths. An incomplete analysis requires
// every poll to survive; consumers must not use partial negative results.
struct AncestorPollRequirements {
  RequiredPolls Polls;
  bool Complete = true;
  bool isRequired(const CallInst &Poll, DominatorTree &DT) const;
};

AncestorPollRequirements
computeAncestorPollRequirements(Loop &L, SafepointLoopAnalysis &Analysis);

// Phase 2 (C2 remove_safepoints keep_one). The latch-closest poll this loop
// owns on the dominator chain, preferring one an ancestor requires (it must
// survive anyway). Returns null if no single poll dominates every back-edge
// path.
CallInst *findKeepOne(Loop &L, LoopInfo &LI, DominatorTree &DT,
                      const RequiredPolls &Required);

// A safepoint poll that SafepointStripMining relocated onto the outer
// back-edge of a strip-mined nest: a jeandle.safepoint_poll call carrying the
// jeandle.strip-mined-poll call-site attribute.
bool isStripMinedPoll(const Instruction &I);

// Locate a candidate nest; this attribute is not a bound proof.
bool isMarkedStripMinedInner(Loop &L);

// The configured interval or, in long counted mode, this inner loop's limit.
// Zero means the loop has no applicable batch bound.
uint64_t getBatchTripCountLimit(Loop &L);

// A count or base used by separate tests must not vary between uses.
bool hasStableBatchBase(Value *Base, SafepointWorkBudget &Work);

constexpr unsigned StripMineStrideOverflowWidenBits = 64;

std::optional<APInt> getConstantAddStep(Value *V, PHINode *Phi);

bool canProveExclusiveNoWrap(const SCEVAddRecExpr *AR, const APInt &Step,
                             const SCEV *LimitS, const Instruction *CtxI,
                             bool Signed, bool Increasing, ScalarEvolution &SE);

bool canProveInclusiveNoWrap(const SCEVAddRecExpr *AR, const APInt &Step,
                             Value *Limit, const SCEV *LimitS,
                             const Instruction *CtxI, bool Signed,
                             bool Increasing, ScalarEvolution &SE);

} // namespace jeandle
} // namespace llvm

#endif // LLVM_TRANSFORMS_JEANDLE_SAFEPOINTUTILS_H
