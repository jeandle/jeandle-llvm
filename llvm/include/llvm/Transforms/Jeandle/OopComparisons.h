//===- OopComparisons.h - Compare Java references in the narrow form ----===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_TRANSFORMS_JEANDLE_OOPCOMPARISONS_H
#define LLVM_TRANSFORMS_JEANDLE_OOPCOMPARISONS_H

#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/IR/PassManager.h"

namespace llvm {

class Function;
class Value;

/// Collect the boolean values that take part in an implicit Java null guard,
/// directly or through a combined condition or a shared deopt block.
void collectImplicitOopChecks(Function &F, SmallPtrSetImpl<Value *> &Checks);

/// Compare Java references in the compressed representation. Equality
/// comparisons and merged references (PHIs and selects) read narrow values,
/// and the decodes that only served them are removed or moved to the block
/// that the comparison proved non-null.
class OopComparisons : public PassInfoMixin<OopComparisons> {
public:
  PreservedAnalyses run(Module &M, ModuleAnalysisManager &MAM);
};

} // namespace llvm

#endif // LLVM_TRANSFORMS_JEANDLE_OOPCOMPARISONS_H
