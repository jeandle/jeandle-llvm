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
  bool *ReachedIterationLimit;

public:
  // Optionally report whether the cap stopped the pass before a fixpoint.
  // The output must remain valid until the pass finishes running.
  explicit PartialEscapeIterative(bool *ReachedIterationLimit = nullptr)
      : ReachedIterationLimit(ReachedIterationLimit) {}
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM);
};

} // namespace llvm

namespace llvm::jeandle {

// True when PEA is enabled (-jeandle-pea) and has at least one round
// (-jeandle-pea-iterations > 0).
bool isPEAEnabled();

} // namespace llvm::jeandle

#endif // LLVM_TRANSFORMS_JEANDLE_PARTIALESCAPEITERATIVE_H
