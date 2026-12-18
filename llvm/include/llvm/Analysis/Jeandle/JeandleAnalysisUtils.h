//===- JeandleAnalysisUtils.h - Analysis utilities --------------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_ANALYSIS_JEANDLE_JEANDLEANALYSISUTILS_H
#define LLVM_ANALYSIS_JEANDLE_JEANDLEANALYSISUTILS_H

#include "llvm/IR/Instructions.h"
#include "llvm/Support/Compiler.h"

namespace llvm {
class Loop;
class Value;
class BasicBlock;
class LazyValueInfo;

/// A jeandle::IsNullEdgeOracle backed by LazyValueInfo: answers "is V provably
/// null on edge FromBB -> ToBB?" via LVI's edge-predicate query. The
/// referenced LVI must stay valid for the queried CFG state — only passes that
/// do not mutate the CFG may hold and use this (LazyValueInfo caches per-block
/// state; splitting or erasing blocks behind its back is unsafe).
struct LVINullEdgeOracle {
  LazyValueInfo &LVI;
  bool operator()(Value *V, BasicBlock *FromBB, BasicBlock *ToBB) const;
};

namespace jeandle {

/// Jeandle's oop conversions and GC lowering require scalar references.
LLVM_ABI bool isOopInstruction(const Instruction &I);

/// Reject loops carrying oop data and identify loops that need a private
/// memory dependence analysis for unordered accesses.
LLVM_ABI bool canVectorizeLoop(const Loop &L, bool &HasUnorderedAccess);

/// Gather/scatter would create a vector of addresses across GC safepoints.
LLVM_ABI bool canVectorizeAddress(const Instruction &LoadOrStore);

LLVM_ABI bool canWidenUnordered(const Instruction &I);

template <typename LoadOrStore>
bool isSimpleForVectorization(const LoadOrStore *I) {
  if (!I->isSimple())
    return I->isUnordered() && canWidenUnordered(*I);
  return !getLoadStoreType(I)->isPtrOrPtrVectorTy() || !isOopInstruction(*I);
}

} // namespace jeandle
} // namespace llvm

#endif
