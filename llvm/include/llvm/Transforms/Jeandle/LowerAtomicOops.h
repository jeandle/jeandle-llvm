//===- LowerAtomicOops.h - Prepare atomic oops for statepoints -----*- C++
//-*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_TRANSFORMS_JEANDLE_LOWERATOMICOOPS_H
#define LLVM_TRANSFORMS_JEANDLE_LOWERATOMICOOPS_H

#include "llvm/IR/PassManager.h"

namespace llvm {

class LowerAtomicOops : public PassInfoMixin<LowerAtomicOops> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM);
};

} // namespace llvm

#endif
