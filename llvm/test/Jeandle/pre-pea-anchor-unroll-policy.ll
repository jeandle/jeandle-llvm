; RUN: opt -passes='pre-pea-allocation-unroll-hints' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='pre-pea-allocation-unroll-hints,loop-unroll<O3;no-partial;no-runtime;no-upperbound;full-unroll-max=128>' -verify-each -S %s | FileCheck %s --check-prefix=UNROLL

target triple = "aarch64-unknown-linux-gnu"
declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i32 @llvm.experimental.deoptimize.i32(...)

; Marker overhead alone must not hide the normal small constant-loop policy.
define i32 @marker80(ptr %out) {
; CHECK-LABEL: define i32 @marker80(
; CHECK: br i1 %again, label %loop, label %exit, !llvm.loop
; CHECK: !"llvm.loop.unroll.full"
; UNROLL-LABEL: define i32 @marker80(
; UNROLL-NOT: %i = phi i32
; UNROLL: ret i32 80
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %body]
  %marker = call i1 @jeandle.loop.anchor.condition()
  br i1 %marker, label %body, label %fail, !jeandle.loop.anchor !0
body:
  store volatile i32 %i, ptr %out
  %next = add nuw nsw i32 %i, 1
  %again = icmp ult i32 %next, 80
  br i1 %again, label %loop, label %exit
exit:
  ret i32 %next
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 %i)]
  ret i32 %r
}
!0 = !{i1 true, i32 0, i32 0}
