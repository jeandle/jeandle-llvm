//===- GCStrategy.h - Jeandle GC Strategy ---------------------------------===//
//
// Copyright (c) 2025, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef JEANDLE_METADATA_H
#define JEANDLE_METADATA_H

namespace llvm::jeandle {

class Metadata {
public:
  static constexpr const char *CurrentThread = "current-thread";

  static constexpr const char *StackPointer = "stack-pointer";

  static constexpr const char *HeapBase = "heap-base";

  // A Java method compilation carries one
  // !{i1 UseCompressedOops, i1 ZeroHeapBase} operand. The second flag is
  // absent in compilations that recorded only whether references are
  // compressed.
  static constexpr const char *JavaMethodCompilation =
      "java-method-compilation";

  // Size of the null page used by the implicit-check machine pass.
  static constexpr const char *NullCheckPageSize =
      "jeandle.null-check-page-size";

  // VM authorization to fault on the first page at a nonzero heap base.
  // Both flags are absent when the page is not protected.
  static constexpr const char *HeapGuardSize = "jeandle.heap-guard-size";
  static constexpr const char *HeapGuardShift = "jeandle.heap-guard-shift";

  static constexpr const char *DynamicCallPatchSize = "dynamic-call-patch-size";

  static constexpr const char *StaticCallPatchSize = "static-call-patch-size";

  static constexpr const char *JavaKlass = "java-klass";

  static constexpr const char *JavaKlassExact = "java-klass-exact";

  static constexpr const char *InlineScopeID = "inline-scope-id";

  // Bytecode origin of a throwing check and its comparison.
  static constexpr const char *NullCheck = "jeandle.null.check";
  static constexpr const char *RangeCheck = "jeandle.range.check";

  // Positive permission for a cold null failure with recompilation feedback.
  // The deopt call retains it when the guarding branch is widened or rebuilt.
  static constexpr const char *ImplicitNullCheck =
      "jeandle-implicit-null-check";

  // Set by inclusive loop versioning on the latch of the slow-path clone so the
  // later strip-mining pass skips it instead of trying to version it again.
  static constexpr const char *InclusiveSlowPath = "jeandle.inclusive.slow";

  // A verified Java int loop lost its last owned poll before O3.
  static constexpr const char *IntCounted = "jeandle.int.counted";

  // A native long induction had a bounded trip count before O3.
  static constexpr const char *BoundedLong = "jeandle.bounded.long";

  // Maximum iterations of the bounded inner loop of a Java long counted loop.
  static constexpr const char *LongCountedInner = "jeandle.long.counted.inner";
  // A terminating loop explicitly marked by a native intrinsic template.
  static constexpr const char *NativeIntrinsicLoop =
      "jeandle.native.intrinsic.loop";

  static constexpr const char *LeafIntrinsicLoop =
      "jeandle.leaf.intrinsic.loop";

  // HotSpot poll-word load, with the request mask as its sole operand.
  static constexpr const char *PollWord = "jeandle.poll.word";
};

enum AddrSpace : unsigned {
  CHeapAddrSpace = 0,
  JavaHeapAddrSpace = 1,
  TLSAddrSpace = 2,
  NarrowOopAddrSpace = 3
};

} // namespace llvm::jeandle

#endif // JEANDLE_METADATA_H
