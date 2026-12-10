//===- ExpandNarrowOopCast.h - Expand narrow oop casts -------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_EXPAND_NARROW_OOP_CAST_H
#define LLVM_EXPAND_NARROW_OOP_CAST_H

#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/IR/PassManager.h"
#include <string>

namespace llvm {

class Value;

/// Collect boolean values that participate in an implicit Java null guard.
void collectImplicitOopChecks(Function &F, SmallPtrSetImpl<Value *> &Checks);

/// Select the representation used for ordinary Java identity comparisons
/// while the original oop SSA values are still available.
class OopComparisons : public PassInfoMixin<OopComparisons> {
public:
  PreservedAnalyses run(Module &M, ModuleAnalysisManager &MAM);
};

class ExpandNarrowOopCast : public PassInfoMixin<ExpandNarrowOopCast> {
  std::string *Diagnostic;

public:
  explicit ExpandNarrowOopCast(std::string *Diagnostic = nullptr)
      : Diagnostic(Diagnostic) {}
  PreservedAnalyses run(Module &M, ModuleAnalysisManager &MAM);
  static bool isRequired() { return true; }
};

class VerifyJeandleOopCasts : public PassInfoMixin<VerifyJeandleOopCasts> {
  std::string *Diagnostic;

public:
  explicit VerifyJeandleOopCasts(std::string *Diagnostic = nullptr)
      : Diagnostic(Diagnostic) {}
  PreservedAnalyses run(Module &M, ModuleAnalysisManager &MAM);
  static bool isRequired() { return true; }
};

} // namespace llvm

#endif // LLVM_EXPAND_NARROW_OOP_CAST_H
