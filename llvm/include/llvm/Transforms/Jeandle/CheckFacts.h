//===- CheckFacts.h - Control-local Java check evidence ----------*- C++
//-*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
#ifndef LLVM_TRANSFORMS_JEANDLE_CHECKFACTS_H
#define LLVM_TRANSFORMS_JEANDLE_CHECKFACTS_H

#include "llvm/IR/InstrTypes.h"
#include "llvm/IR/PassManager.h"
#include <optional>

namespace llvm {
class AssumptionCache;
class DominatorTree;
class LoopInfo;
class ScalarEvolution;

namespace jeandle {

enum class CheckProofReason {
  Proven,
  Budget,
  Unsupported,
  Undefined,
  Nullable,
  Ungrounded,
  HistoricalReceiver,
  IrreducibleCFG,
  NativeWidthWrap,
  MissingRelation
};

// Evidence is valid only at Point in the unmodified IR. A successful integer
// proof uses unsigned ordering at NativeWidth; it never supplies nowrap flags.
struct CheckProof {
  CheckProofReason Reason;
  const Instruction *Point;
  unsigned NativeWidth = 0;
  const Value *Subject = nullptr;
  const Value *Limit = nullptr;
  explicit operator bool() const { return Reason == CheckProofReason::Proven; }
};

const char *checkProofReasonName(CheckProofReason Reason);

// Read-only queries. No state or cached evidence survives a query or mutation.
// Bound the operand paths explored by ValueTracking, including repeated
// visits to the same definition through different PHI predecessors.
bool isCheckValueDefined(Value *V, AssumptionCache *AC = nullptr,
                         Instruction *Point = nullptr,
                         DominatorTree *DT = nullptr,
                         unsigned *Budget = nullptr);
Value *matchOopConversion(Value *V);
// Reuse the compilation's encoding mode across queries in one function.
// Each proof still uses its own program point and traversal budget.
class OopCheckFacts {
  DominatorTree &DT;
  AssumptionCache &AC;
  std::optional<bool> Compressed;

public:
  OopCheckFacts(DominatorTree &DT, AssumptionCache &AC) : DT(DT), AC(AC) {}
  bool usesCompressedOops();
  bool isKnownNull(Value *V, Instruction *Point);
  bool isKnownNull(Use &U);
  CheckProof knownDefinedNonNull(Value *V, Instruction *Point, LoopInfo &LI);
};

Value *checkArrayIdentity(Value *V, Instruction *Point, DominatorTree &DT,
                          AssumptionCache &AC);
CheckProof knownDefinedNonNull(Value *V, Instruction *Point, DominatorTree &DT,
                               AssumptionCache &AC, LoopInfo &LI);
CheckProof proveUnsignedLessThan(Value *Index, Value *Length,
                                 Instruction *Point, DominatorTree &DT,
                                 AssumptionCache &AC,
                                 ScalarEvolution *SE = nullptr);

// Collect all proofs before replacing comparisons. Callers must invalidate
// analyses after a change before asking further queries.
bool foldResidualCheckFacts(Function &F, FunctionAnalysisManager &FAM);

} // namespace jeandle
} // namespace llvm
#endif
