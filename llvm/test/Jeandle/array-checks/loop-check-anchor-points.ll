; RUN: opt -passes='jeandle-loop-check-anchor-length-points' -pass-remarks-missed=jeandle-loop-check-anchors -disable-output %s 2>&1 | FileCheck %s --check-prefix=REMARK
; REMARK: no-recovery-anchor
; RUN: opt -passes='jeandle-loop-check-anchor-length-points' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='require<memoryssa>,jeandle-loop-check-anchor-length-points,verify<memoryssa>' -verify-memoryssa -disable-output %s

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare i32 @jeandle.arraylength(ptr) nounwind willreturn memory(read)
declare void @effect()

; Length cannot be hoisted through null, so the bounds check needs a second
; checkpoint after the safe length read, sharing the real entry deopt state.
define i32 @safe(ptr noundef nonnull %a, i32 %n) {
; CHECK-LABEL: define i32 @safe(
; CHECK: preheader:
; CHECK: %len = call i32 @jeandle.arraylength(ptr %a)
; CHECK: icmp ult i32 0, %len
; CHECK: call i1 @jeandle.loop.anchor.condition()
; CHECK: br i1 {{.*}}, label %{{.*}}, label %anchor.fail, !jeandle.loop.anchor {{.*}}, !jeandle.loop.widening.point
; CHECK: loop:
; CHECK: br i1 true, label %body, label %fail
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %preheader, label %anchor.fail, !jeandle.loop.anchor !0
preheader:
  %len = call i32 @jeandle.arraylength(ptr %a)
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %body]
  %ok = icmp ult i32 0, %len
  %wc = call i1 @llvm.experimental.widenable.condition()
  %g = and i1 %ok, %wc
  br i1 %g, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
anchor.fail:
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %a)]
  ret i32 %ar
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"(ptr %a)]
  ret i32 %r
}

; Reusing the earlier state after a call would replay its observable effect.
define i32 @effect_blocks_point(ptr noundef nonnull %a, i32 %n) {
; CHECK-LABEL: define i32 @effect_blocks_point(
; CHECK: preheader:
; CHECK: call void @effect()
; CHECK: %len = call i32 @jeandle.arraylength(ptr %a)
; CHECK-NEXT: br label %loop
; CHECK: loop:
; CHECK: br i1 %g, label %body, label %fail
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %preheader, label %anchor.fail, !jeandle.loop.anchor !0
preheader:
  call void @effect()
  %len = call i32 @jeandle.arraylength(ptr %a)
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %body]
  %ok = icmp ult i32 0, %len
  %wc = call i1 @llvm.experimental.widenable.condition()
  %g = and i1 %ok, %wc
  br i1 %g, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
anchor.fail:
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %a)]
  ret i32 %ar
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"(ptr %a)]
  ret i32 %r
}
!0 = !{i1 true, i32 0, i32 0}
