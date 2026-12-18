; RUN: opt -passes='require<memoryssa>,jeandle-loop-check-anchor-length-points,verify<memoryssa>' -verify-each -verify-memoryssa -pass-remarks-analysis=jeandle-loop-check-anchors -S %s 2>&1 | FileCheck %s
;
; Both preheaders can reuse the state of their own entry. Splitting either
; one adds only a terminal recovery edge. Recompute regions once for both.
; CHECK: points=2, region-rebuilds=1, widening-runs=2, folded-guards=2
; CHECK-LABEL: define i32 @independent(
; CHECK: br i1 {{.*}}, label %{{.*}}, label %anchor.fail1, !jeandle.loop.anchor {{.*}}, !jeandle.loop.widening.point
; CHECK: br i1 true, label %body1, label %fail
; CHECK: br i1 {{.*}}, label %{{.*}}, label %anchor.fail2, !jeandle.loop.anchor {{.*}}, !jeandle.loop.widening.point
; CHECK: br i1 true, label %body2, label %fail

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare i32 @jeandle.arraylength(ptr) nounwind willreturn memory(read)

define i32 @independent(ptr noundef nonnull %a, ptr noundef nonnull %b, i32 %n) {
entry:
  %anchor1 = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor1, label %pre1, label %anchor.fail1, !jeandle.loop.anchor !0
pre1:
  %len1 = call i32 @jeandle.arraylength(ptr %a)
  br label %loop1
loop1:
  %i = phi i32 [0, %pre1], [%in, %body1]
  %ok1 = icmp ult i32 0, %len1
  %wc1 = call i1 @llvm.experimental.widenable.condition()
  %g1 = and i1 %ok1, %wc1
  br i1 %g1, label %body1, label %fail
body1:
  %in = add i32 %i, 1
  %more1 = icmp slt i32 %in, %n
  br i1 %more1, label %loop1, label %next
next:
  %anchor2 = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor2, label %pre2, label %anchor.fail2, !jeandle.loop.anchor !0
pre2:
  %len2 = call i32 @jeandle.arraylength(ptr %b)
  br label %loop2
loop2:
  %j = phi i32 [0, %pre2], [%jn, %body2]
  %ok2 = icmp ult i32 0, %len2
  %wc2 = call i1 @llvm.experimental.widenable.condition()
  %g2 = and i1 %ok2, %wc2
  br i1 %g2, label %body2, label %fail
body2:
  %jn = add i32 %j, 1
  %more2 = icmp slt i32 %jn, %n
  br i1 %more2, label %loop2, label %done
done:
  ret i32 %jn
anchor.fail1:
  %r1 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %a)]
  ret i32 %r1
anchor.fail2:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %b)]
  ret i32 %r2
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"()]
  ret i32 %r
}
!0 = !{i1 true, i32 0, i32 0}
