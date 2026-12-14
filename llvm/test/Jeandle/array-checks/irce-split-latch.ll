; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning,jeandle-check-loop-unroll-policy' -verify-each -S %s | FileCheck %s
;
; A new batch latch moves the original IRCE exit into the loop. Its high
; backedge weight reflects the poll interval, not the residual trip count.
define i32 @batched_suffix(ptr %data, i32 noundef %end, i32 noundef %offset, i32 noundef %batch) {
; CHECK-LABEL: define i32 @batched_suffix(
; CHECK-NOT: affine.fast
; CHECK: %ok = icmp ult
; CHECK: br i1 %ok, label %body, label %fail
; CHECK: br i1 %again, label %latch, label %exit, !loop_constrainer.loop.clone
; CHECK: br i1 %more, label %loop, label %done, !prof {{.*}}, !llvm.loop ![[LOOP:[0-9]+]]
; CHECK: ![[LOOP]] = distinct !{![[LOOP]], ![[DISABLE:[0-9]+]]}
; CHECK: ![[DISABLE]] = !{!"llvm.loop.unroll.runtime.disable"}
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, 1024
  br i1 %ok, label %body, label %fail, !prof !0
body:
  %p = getelementptr i32, ptr %data, i32 %index
  %v = load volatile i32, ptr %p, !jeandle.array.access !1
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %latch, label %exit, !loop_constrainer.loop.clone !1
latch:
  %more = icmp ult i32 %next, %batch
  br i1 %more, label %loop, label %done, !prof !0
fail:
  ret i32 -1
exit:
  ret i32 0
done:
  ret i32 1
}

!java-method-compilation = !{}
!0 = !{!"branch_weights", i32 999, i32 1}
!1 = !{i32 2}
