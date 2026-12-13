//===- HeapAccess.h - Java heap access metadata ---------------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_IR_JEANDLE_HEAPACCESS_H
#define LLVM_IR_JEANDLE_HEAPACCESS_H

#include "llvm/IR/MDBuilder.h"

namespace llvm::jeandle {

// A declared oop field (including a static on a Class mirror) cannot overlap
// primitive array data. Keep all primitive kinds in one alias class: Unsafe
// can access the same payload with different widths and representations.
// Unclassified accesses, including arbitrary Unsafe addresses, stay untagged.
enum class HeapAccess { ReferenceField, PrimitiveArray };

inline MDNode *getHeapAccessTag(LLVMContext &Ctx, HeapAccess Access) {
  MDBuilder MD(Ctx);
  MDNode *Root = MD.createTBAARoot("Jeandle Java heap");
  MDNode *Ty = MD.createTBAAScalarTypeNode(
      Access == HeapAccess::ReferenceField ? "oop field" : "primitive array",
      Root);
  return MD.createTBAAStructTagNode(Ty, Ty, 0);
}

} // namespace llvm::jeandle

#endif // LLVM_IR_JEANDLE_HEAPACCESS_H
