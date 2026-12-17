//===- CheckOptimization.h - Java checks -----------------------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_TRANSFORMS_JEANDLE_CHECKOPTIMIZATION_H
#define LLVM_TRANSFORMS_JEANDLE_CHECKOPTIMIZATION_H

#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/LoopAnalysisManager.h"
#include "llvm/IR/PassManager.h"
#include <optional>

namespace llvm {

class CallBase;

namespace jeandle {
/// A statepoint ID can identify a unique static call site in the VM.
bool canCloneCheckCall(const CallBase &CB);
bool canCloneCheckLoop(const Loop &L);

/// Size limits shared by the Java check transforms. Start from the current
/// function at each pass boundary so earlier clones and simplifications
/// count toward the next decision. Charge bundle operands separately.
class CheckGrowthBudget {
  Function &F;
  uint64_t Instructions;
  std::optional<uint64_t> State;

public:
  static constexpr unsigned MaxInstructions = 10000;
  static constexpr unsigned MaxStateOperands = 16384;

  explicit CheckGrowthBudget(Function &F);
  bool fits(uint64_t AddedIR, uint64_t AddedState);
  void charge(uint64_t AddedIR, uint64_t AddedState) {
    Instructions += AddedIR;
    if (State)
      *State += AddedState;
  }
};
} // namespace jeandle

class BranchInst;
class Value;

// Classify surviving source comparisons and direct check-recovery edges.
// This is a discovery hint. It supplies no range or nullness proof.
bool isJavaCheckBranch(const BranchInst &BI);
void collectJavaCheckConditions(Function &F,
                                SmallPtrSetImpl<Value *> &Conditions);

bool foldProfiledLoopRangeChecks(Function &F, FunctionAnalysisManager &FAM,
                                 unsigned MaxTripCount);

bool markFullyInitializedArrayLoads(Function &F, FunctionAnalysisManager &FAM);

class DropLoweredRangeAssumes : public PassInfoMixin<DropLoweredRangeAssumes> {
public:
  PreservedAnalyses run(Module &M, ModuleAnalysisManager &AM);
};

class InitializedArrayLoads : public PassInfoMixin<InitializedArrayLoads> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM);
};

class CheckPreparation : public PassInfoMixin<CheckPreparation> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM);
};

class CheckOptimization : public PassInfoMixin<CheckOptimization> {
  bool Late;

public:
  explicit CheckOptimization(bool Late = false) : Late(Late) {}
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM);
};

class NullCheckElimination : public PassInfoMixin<NullCheckElimination> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM);
};

class CheckLoopUnrollPolicy : public PassInfoMixin<CheckLoopUnrollPolicy> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM);
};

class LPMUpdater;

class UnswitchCheckLoop : public PassInfoMixin<UnswitchCheckLoop> {
public:
  PreservedAnalyses run(Loop &L, LoopAnalysisManager &AM,
                        LoopStandardAnalysisResults &AR, LPMUpdater &U);
};

class UnswitchDeoptExit : public PassInfoMixin<UnswitchDeoptExit> {
public:
  PreservedAnalyses run(Loop &L, LoopAnalysisManager &AM,
                        LoopStandardAnalysisResults &AR, LPMUpdater &U);
};

} // namespace llvm

#endif
