//===- NarrowOopDeopt.h - Narrow Java frame-state slots ---------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_TRANSFORMS_JEANDLE_NARROWOOPDEOPT_H
#define LLVM_TRANSFORMS_JEANDLE_NARROWOOPDEOPT_H

#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/SmallPtrSet.h"
#include <cstdint>

namespace llvm {
class CallBase;
class Use;
class Value;

namespace jeandle {

/// A local or expression-stack slot eligible for a compressed value: its narrow
/// encoding and the call operand that carries the encoding.
struct NarrowOopSlot {
  uint64_t Encoding;
  unsigned EncodingOperand;
};

/// Cache eligible local and expression-stack operands while folding comparisons
/// in a function. Calls and their bundle layouts remain in place.
class NarrowOopDeoptSlots {
  SmallPtrSet<const CallBase *, 8> ParsedCalls;
  DenseMap<const Use *, NarrowOopSlot> NarrowEncodings;

public:
  bool contains(const Use &U);
  void narrow(Use &U, Value *Narrow) const;
};

} // namespace jeandle
} // namespace llvm

#endif
