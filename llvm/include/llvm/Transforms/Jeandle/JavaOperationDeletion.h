//===- JavaOperationDeletion.h - Erase lowered JavaOps --------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Drop template definitions as soon as their last IR or name-based use is
// past. The inline parser and the late GC lowering can introduce new uses.
//===----------------------------------------------------------------------===//

#ifndef LLVM_JEANDLE_JAVA_OP_DELETION_H
#define LLVM_JEANDLE_JAVA_OP_DELETION_H

#include "llvm/IR/PassManager.h"

namespace llvm {

class JavaOperationDeletion : public PassInfoMixin<JavaOperationDeletion> {
public:
  enum Stage { BeforeInline, AfterInline, BeforeO3, Final };

  explicit JavaOperationDeletion(Stage S = Final) : S(S) {}

  void printPipeline(raw_ostream &OS,
                     function_ref<StringRef(StringRef)> MapClassName2PassName);

  PreservedAnalyses run(Module &M, ModuleAnalysisManager &MAM);

private:
  Stage S;
};

} // namespace llvm

#endif // LLVM_JEANDLE_JAVA_OP_DELETION_H
