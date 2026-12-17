//===- InductiveRangeCheckElimination.h - IRCE ------------------*- C++ -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file provides the interface for the Inductive Range Check Elimination
// loop pass.
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_TRANSFORMS_SCALAR_INDUCTIVERANGECHECKELIMINATION_H
#define LLVM_TRANSFORMS_SCALAR_INDUCTIVERANGECHECKELIMINATION_H

#include "llvm/ADT/STLFunctionalExtras.h"
#include "llvm/IR/PassManager.h"

namespace llvm {

class Loop;

class IRCEPass : public PassInfoMixin<IRCEPass> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &AM);

  /// Consult Filter before constraining a loop with a safe iteration range.
  /// Loop simplification and branch canonicalization still apply to all loops.
  PreservedAnalyses runWithLoopFilter(Function &F, FunctionAnalysisManager &AM,
                                      function_ref<bool(const Loop &)> Filter);
};

} // end namespace llvm

#endif // LLVM_TRANSFORMS_SCALAR_INDUCTIVERANGECHECKELIMINATION_H
