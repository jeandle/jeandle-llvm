; RUN: opt -passes=safepoint-poll-elimination -jeandle-loop-strip-mining-iter=0 -S < %s \
; RUN:   | FileCheck %s

; The 5000-iteration loop exceeds the short-loop budget with batching off.

declare hotspotcc void @jeandle.safepoint_poll()

define void @above_budget(ptr %a) "java-method" gc "safepoint-in-loop-example" {
entry:
  br label %loop.header

loop.header:
  %iv = phi i32 [ 0, %entry ], [ %iv.next, %loop.header ]
  call hotspotcc void @jeandle.safepoint_poll()
  %p = getelementptr inbounds i32, ptr %a, i32 %iv
  store i32 0, ptr %p
  %iv.next = add nuw nsw i32 %iv, 1
  %exit.cond = icmp slt i32 %iv.next, 5000
  br i1 %exit.cond, label %loop.header, label %exit

exit:
  ret void
}

!java-method-compilation = !{}

; CHECK-LABEL: @above_budget(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
