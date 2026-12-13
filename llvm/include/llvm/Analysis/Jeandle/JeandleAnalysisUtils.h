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

#include <cstdint>
#include <optional>

namespace llvm {
class BasicBlock;
class DataLayout;
class DominatorTree;
class Instruction;
class LazyValueInfo;
class Value;

/// A jeandle::IsNullEdgeOracle backed by LazyValueInfo: answers "is V provably
/// null on edge FromBB -> ToBB?" via LVI's edge-predicate query. The
/// referenced LVI must stay valid for the queried CFG state — only passes that
/// do not mutate the CFG may hold and use this (LazyValueInfo caches per-block
/// state; splitting or erasing blocks behind its back is unsafe).
struct LVINullEdgeOracle {
  LazyValueInfo &LVI;
  bool operator()(Value *V, BasicBlock *FromBB, BasicBlock *ToBB) const;
};

/// Prove non-nullness at a use without inferring it from JavaType, whose
/// facts are conditional on the queried oop being non-null.
bool isKnownNonNullAt(Value *Receiver, Instruction *Query, DominatorTree &DT,
                      const DataLayout &DL, LazyValueInfo &LVI);

/// Evaluate instanceof for the non-null alternatives of Obj. A consumer
/// accepting null must independently account for that case.
std::optional<bool> evaluateObjectCheck(Value *Obj, uintptr_t SuperKlass,
                                        Instruction *Context, DominatorTree &DT,
                                        LVINullEdgeOracle IsNullEdge);

/// A covariant array bound cannot establish the runtime component klass.
/// Return zero unless the array is non-null and its type is exact.
uintptr_t getExactArrayComponentKlass(Value *Array, Instruction *Context,
                                      DominatorTree &DT,
                                      LVINullEdgeOracle IsNullEdge);

} // namespace llvm

#endif
