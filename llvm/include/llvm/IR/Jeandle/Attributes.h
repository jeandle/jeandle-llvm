//===- Attributes.h - Jeandle Attributes ----------------------------------===//
//
// Copyright (c) 2025, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef JEANDLE_ATTRIBUTE_H
#define JEANDLE_ATTRIBUTE_H

#include "llvm/IR/Attributes.h"

namespace llvm::jeandle {

class Attribute {
public:
  /// Function attributes attached to Jeandle-compiled functions.
  static constexpr const char *UseCompressedOops = "use-compressed-oops";

  static constexpr const char *LowerPhase = "lower-phase";

  static constexpr const char *JavaMethod = "java-method";

  /// The entry resumes a live interpreter frame.
  static constexpr const char *OSREntry = "jeandle.osr-entry";

  static constexpr const char *JavaAccessorMethod = "java-accessor-method";

  /// Function contract: "none" promises no Java heap writes, including all
  /// runtime callees. Heap reads and native/TLS/card/queue writes may occur.
  /// This does not imply readonly, nosync, or absence of other side effects.
  static constexpr const char *JavaHeapWrite = "jeandle-java-heap-write";

  /// Java type attributes attached to function parameters, function returns,
  /// and call/invoke returns.
  static constexpr const char *JavaKlass = "java-klass";

  static constexpr const char *JavaKlassExact = "java-klass-exact";

  /// Call-site attributes attached to CallBase instructions.
  ///
  /// Java bytecode invokes are emitted as InvokeInsts, while VM calls may use
  /// CallInsts. Both are represented by CallBase.
  static constexpr const char *StatepointID = "statepoint-id";

  static constexpr const char *StatepointNumPatchBytes =
      "statepoint-num-patch-bytes";

  /// Marks a function whose call sites carry a "deopt" operand bundle for
  /// deoptimization STATE but are NOT genuine safepoints: a leaf/alloc/lock
  /// fast path that may deopt but never actually polls / reaches a VM
  /// safepoint every invocation. Mirrors C2's
  /// AllocateNode::AbstractLockNode::UnlockNode::CallLeafNode overriding
  /// `guaranteed_safepoint()` to false. The coverage logic (loop analyze,
  /// adjacency collapse, the coverage verifier) must treat such a call as NOT
  /// covering a loop, so its surrounding polls are not deleted as redundant.
  static constexpr const char *NotGuaranteedSafepoint =
      "jeandle.not-guaranteed-safepoint";

  /// Call-site attribute attached by SafepointStripMining to the safepoint
  /// poll it relocates onto the outer back-edge of a strip-mined loop nest.
  /// The attribute identifies the nest: a loop whose parent loop's latch holds
  /// a poll carrying it is the poll-free, batch-bounded inner loop. Marking
  /// the relocated poll itself means the marker cannot outlive the coverage it
  /// certifies.
  static constexpr const char *StripMinedPoll = "jeandle.strip-mined-poll";

  /// A parent poll serving the final batch of a nested strip-mined loop.
  /// Keep this poll even if the parent has independent backedge coverage.
  /// Unlike StripMinedPoll, it does not identify a batch-bounded loop.
  static constexpr const char *StripMinedExitPoll =
      "jeandle.strip-mined-exit-poll";

  /// Call-site attributes attached to java call(InvokeInsts).
  static constexpr const char *Bytecode = "bytecode";

  static constexpr const char *DeclaredHolder = "declared-holder";

  static constexpr const char *MhIntrinsicName = "mh-intrinsic-name";

  static constexpr const char *MonomorphicTarget = "monomorphic-target";

  /// Marks virtual fallback calls that must not be profile-devirtualized again.
  static constexpr const char *ProfileDevirtualizationMiss =
      "profile-devirtualization-miss";

  /// Classification attributes attached to jeandle.copy call sites.
  static constexpr const char *CopyKind = "jeandle.copy.kind";

  static constexpr const char *ValidatedCopy = "jeandle.copy.validated";

  static constexpr const char *CopyNegativeLengthGuard =
      "jeandle.copy.negative-length-guard";

  static constexpr const char *CopyTightlyCoupledAllocation =
      "jeandle.copy.tightly-coupled-allocation";

  static constexpr const char *CopyKindArrayCopy = "arraycopy";
  static constexpr const char *CopyKindCopyOf = "copyof";
  static constexpr const char *CopyKindCopyOfRange = "copyof-range";
  static constexpr const char *CopyKindCloneInstance = "clone-instance";
  static constexpr const char *CopyKindCloneArray = "clone-array";
  static constexpr const char *CopyKindCloneReferenceArray =
      "clone-reference-array";
};

} // namespace llvm::jeandle

#endif // JEANDLE_ATTRIBUTE_H
