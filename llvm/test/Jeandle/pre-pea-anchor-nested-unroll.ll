; RUN: opt -passes='pre-pea-full-unroll' -verify-each -S %s | FileCheck %s

target triple = "aarch64-unknown-linux-gnu"
declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i32 @llvm.experimental.deoptimize.i32(...)

; The outer loop becomes eligible only after expansion of the inner loop.
; Each decision must use fresh SCEV and share the function growth budgets.
define i32 @nested(ptr %out) {
; CHECK-LABEL: define i32 @nested(
; CHECK-NOT: %i = phi i32
; CHECK-NOT: %o = phi i32
; CHECK: ret i32 2
entry:
  br label %outer
outer:
  %o = phi i32 [0, %entry], [%onext, %outer.latch]
  br label %inner
inner:
  %i = phi i32 [0, %outer], [%inext, %body]
  %marker = call i1 @jeandle.loop.anchor.condition()
  br i1 %marker, label %body, label %fail, !jeandle.loop.anchor !0
body:
  store volatile i32 %i, ptr %out
  %inext = add nuw nsw i32 %i, 1
  %again = icmp ult i32 %inext, 80
  br i1 %again, label %inner, label %outer.latch
outer.latch:
  %onext = add nuw nsw i32 %o, 1
  %more = icmp ult i32 %onext, 2
  br i1 %more, label %outer, label %exit
exit:
  ret i32 %onext
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 %o, i32 %i)]
  ret i32 %r
}
!0 = !{i1 true, i32 4, i32 4}
