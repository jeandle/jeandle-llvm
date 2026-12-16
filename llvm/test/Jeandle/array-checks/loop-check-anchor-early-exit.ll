; RUN: opt -passes='jeandle-check-optimization' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='jeandle-check-optimization' -jeandle-optimize-checks=false -verify-each -S %s | FileCheck %s

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i32 @llvm.experimental.deoptimize.i32(...)

; A malformed module must still never emit an unresolved temporary call.
; This module deliberately has no Java compilation metadata.
define i32 @no_compilation_metadata() {
; CHECK-LABEL: define i32 @no_compilation_metadata(
; CHECK-NOT: call i1 @jeandle.loop.anchor.condition
; CHECK: ret i32 7
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %done, label %fail, !jeandle.loop.anchor !0
done:
  ret i32 7
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %r
}

!0 = !{i1 false, i32 0, i32 0}
