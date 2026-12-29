//===- JeandleRuntimeMemoryAA.h - Runtime effects ---------------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_ANALYSIS_JEANDLE_JEANDLERUNTIMEMEMORYAA_H
#define LLVM_ANALYSIS_JEANDLE_JEANDLERUNTIMEMEMORYAA_H

#include "llvm/Analysis/AliasAnalysis.h"
#include "llvm/IR/PassManager.h"

namespace llvm {

class DataLayout;

/// Refine only the writes of safepoint polls and of explicitly contracted
/// leaf runtime operations against proven Java heap locations. Native effects
/// and heap reads remain.
class JeandleRuntimeMemoryAAResult : public AAResultBase {
  const DataLayout &DL;

public:
  JeandleRuntimeMemoryAAResult(const DataLayout &DL) : DL(DL) {}
  using AAResultBase::getModRefInfo;

  // Only the data layout of the module is kept. Every location fact is
  // inspected at the query; no IR or VM state is cached.
  bool invalidate(Function &, const PreservedAnalyses &,
                  FunctionAnalysisManager::Invalidator &) {
    return false;
  }

  LLVM_ABI ModRefInfo getModRefInfo(const CallBase *Call,
                                    const MemoryLocation &Loc,
                                    AAQueryInfo &AAQI);
};

class JeandleRuntimeMemoryAA
    : public AnalysisInfoMixin<JeandleRuntimeMemoryAA> {
  friend AnalysisInfoMixin<JeandleRuntimeMemoryAA>;
  LLVM_ABI static AnalysisKey Key;

public:
  using Result = JeandleRuntimeMemoryAAResult;
  Result run(Function &F, FunctionAnalysisManager &) {
    return Result(F.getDataLayout());
  }
};

} // namespace llvm

#endif
