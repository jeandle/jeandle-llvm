//===- LoopCheckAnchors.h - Java loop recovery checkpoints ------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
#ifndef LLVM_TRANSFORMS_JEANDLE_LOOPCHECKANCHORS_H
#define LLVM_TRANSFORMS_JEANDLE_LOOPCHECKANCHORS_H

#include "llvm/IR/PassManager.h"

namespace llvm {

class Instruction;
class BasicBlock;

inline constexpr StringLiteral LoopCheckAnchorDisabled =
    "jeandle-anchor-absorption-disabled";

bool isLoopCheckAnchor(const Instruction &I);
bool isExclusiveLoopCheckAnchorDeopt(const BasicBlock &BB);
unsigned countLoopCheckAnchorScaffolding(const Function &F);

class LoopCheckAnchorMaintenance
    : public PassInfoMixin<LoopCheckAnchorMaintenance> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &AM);
};

class LoopCheckAnchorAbsorption
    : public PassInfoMixin<LoopCheckAnchorAbsorption> {
  unsigned *RegionalRuns;
  bool AddLengthPoints;
  bool RunLegacyGW;

public:
  explicit LoopCheckAnchorAbsorption(unsigned *RegionalRuns = nullptr,
                                     bool AddLengthPoints = false,
                                     bool RunLegacyGW = false)
      : RegionalRuns(RegionalRuns), AddLengthPoints(AddLengthPoints),
        RunLegacyGW(RunLegacyGW) {}
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &AM);
};

class LowerLoopCheckAnchors : public PassInfoMixin<LowerLoopCheckAnchors> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &AM);
};

} // namespace llvm
#endif
