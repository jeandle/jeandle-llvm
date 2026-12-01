//===- AtomicMergedStoreGuard.h - Guard atomic merged stores ----*- C++ -*-===//
//
// Copyright (c) 2026, The Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef JEANDLE_ATOMIC_MERGED_STORE_GUARD_H
#define JEANDLE_ATOMIC_MERGED_STORE_GUARD_H

namespace llvm {

class Module;

/// Mark atomic merged stores as volatile after the Jeandle pipeline.
///
/// This prevents the generic CodeGenPrepare merged-store splitter from
/// replacing one atomic memory operation with two ordinary stores.
void guardAtomicMergedStores(Module &M);

} // namespace llvm

#endif // JEANDLE_ATOMIC_MERGED_STORE_GUARD_H
