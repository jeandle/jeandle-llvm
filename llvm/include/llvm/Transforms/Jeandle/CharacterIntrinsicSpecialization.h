//===- CharacterIntrinsicSpecialization.h -----------------------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_TRANSFORMS_JEANDLE_CHARACTERINTRINSICSPECIALIZATION_H
#define LLVM_TRANSFORMS_JEANDLE_CHARACTERINTRINSICSPECIALIZATION_H

#include "llvm/IR/PassManager.h"

namespace llvm {
class CharacterIntrinsicSpecialization
    : public PassInfoMixin<CharacterIntrinsicSpecialization> {
  bool ExpandLargeArrays;
  bool ExpandDynamic;

public:
  explicit CharacterIntrinsicSpecialization(bool ExpandLargeArrays = true,
                                            bool ExpandDynamic = false)
      : ExpandLargeArrays(ExpandLargeArrays), ExpandDynamic(ExpandDynamic) {}
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &AM);
};
} // namespace llvm

#endif
