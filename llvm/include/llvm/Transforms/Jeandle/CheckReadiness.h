//===- CheckReadiness.h - Loop check diagnostics -----------------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
#ifndef LLVM_TRANSFORMS_JEANDLE_CHECKREADINESS_H
#define LLVM_TRANSFORMS_JEANDLE_CHECKREADINESS_H

#include "llvm/IR/PassManager.h"

namespace llvm {

// Optional source inventory for later diagnostics, never an optimization proof.
// Called before checks are transformed; no work is done unless enabled.
void recordCheckProvenance(Function &F);
void recordCheckOutcomes(Function &F);

class CheckReadiness : public PassInfoMixin<CheckReadiness> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM);
};
} // namespace llvm
#endif
