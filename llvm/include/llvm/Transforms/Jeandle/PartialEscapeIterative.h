//===- PartialEscapeIterative.h - PEA outer fixpoint ------------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Outer fixpoint. Runs PartialEscapeAnalysis + PartialEscapeTransform in a
// bounded loop, running canonicalization passes (ADCE + SimplifyCFG +
// LoopSimplify + scalar widening CSE + InstCombine) in each round so new
// scalar-replacement opportunities are exposed for the next round.
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_TRANSFORMS_JEANDLE_PARTIALESCAPEITERATIVE_H
#define LLVM_TRANSFORMS_JEANDLE_PARTIALESCAPEITERATIVE_H

#include "llvm/IR/PassManager.h"

namespace llvm {

// Drives the PEA outer fixpoint (see PartialEscapeIterative.cpp's file
// header for the convergence condition).
class PartialEscapeIterative : public PassInfoMixin<PartialEscapeIterative> {
public:
  // MaxRounds caps the rounds of one run; 0 selects -jeandle-pea-iterations.
  explicit PartialEscapeIterative(unsigned MaxRounds = 0)
      : MaxRounds(MaxRounds) {}

  // When TransformChanged is non-null it is always assigned: true when the
  // PEA transform changed IR in at least one executed round, false otherwise
  // (no round executes when the metadata gate or a zero round cap applies).
  // It excludes canonicalization changes; the return value covers both.
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM,
                        bool *TransformChanged = nullptr);

private:
  unsigned MaxRounds;
};

} // namespace llvm

namespace llvm::jeandle {

// True when PEA is enabled (-jeandle-pea) and has at least one round
// (-jeandle-pea-iterations > 0).
bool isPEAEnabled();

} // namespace llvm::jeandle

#endif // LLVM_TRANSFORMS_JEANDLE_PARTIALESCAPEITERATIVE_H
