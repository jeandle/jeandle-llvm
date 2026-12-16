; RUN: opt -passes='jeandle-loop-check-anchor-absorption,jeandle-loop-check-anchor-absorption' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='require<memoryssa>,jeandle-loop-check-anchor-absorption,verify<memoryssa>,jeandle-loop-check-anchor-absorption,verify<memoryssa>' -verify-memoryssa -disable-output %s

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)

; The inner checkpoint starts with a real check from an earlier absorption.
; Moving that check to outer must leave a reusable canonical inner marker,
; without a dead conjunction retaining a second use of its call.
define i32 @restore(ptr noundef %a, i32 %n) {
; CHECK-LABEL: define i32 @restore(
; CHECK: entry:
; CHECK: %nonnull = icmp ne ptr %a, null
; CHECK: call i1 @jeandle.loop.anchor.condition()
; CHECK: outer:
; CHECK: %inner.ok = icmp ult i32 %j, 100
; CHECK: %inner.marker = call i1 @jeandle.loop.anchor.condition()
; CHECK: and i1 {{.*}}%inner.marker
; CHECK: inner:
; CHECK: br i1 true, label %inner.body, label %fail
entry:
  %outer.marker = call i1 @jeandle.loop.anchor.condition()
  br i1 %outer.marker, label %outer, label %outer.fail, !jeandle.loop.anchor !0
outer:
  %j = phi i32 [0, %entry], [%jn, %outer.body]
  %nonnull = icmp ne ptr %a, null
  %inner.marker = call i1 @jeandle.loop.anchor.condition()
  %previous = and i1 %nonnull, %inner.marker
  br i1 %previous, label %inner, label %inner.fail, !jeandle.loop.anchor !1
inner:
  %i = phi i32 [0, %outer], [%in, %inner.body]
  %inner.ok = icmp ult i32 %j, 100
  %wc = call i1 @llvm.experimental.widenable.condition()
  %g = and i1 %inner.ok, %wc
  br i1 %g, label %inner.body, label %fail
inner.body:
  %in = add i32 %i, 1
  %im = icmp slt i32 %in, %n
  br i1 %im, label %inner, label %outer.body
outer.body:
  %jn = add i32 %j, 1
  %jm = icmp slt i32 %jn, %n
  br i1 %jm, label %outer, label %done
done:
  ret i32 %jn
outer.fail:
  %r0 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 0)]
  ret i32 %r0
inner.fail:
  %r1 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 %j)]
  ret i32 %r1
fail:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"(i32 %i, i32 %j)]
  ret i32 %r2
}
!0 = !{i1 true, i32 0, i32 0}
!1 = !{i1 true, i32 10, i32 10}
