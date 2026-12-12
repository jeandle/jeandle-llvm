; RUN: opt -passes='safepoint-poll-elimination<after-strip-mining>' -jeandle-loop-strip-mining-iter=1000 -S < %s \
; RUN:   | FileCheck %s
; RUN: opt -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -S %s | FileCheck %s --check-prefix=COUNTED

; A counted loop above the positive batch budget still needs a poll until
; strip mining runs. With counted-loop polling disabled its backedge is free.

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
  %exit.cond = icmp slt i32 %iv.next, 4096
  br i1 %exit.cond, label %loop.header, label %exit

exit:
  ret void
}

!java-method-compilation = !{}

; CHECK-LABEL: @above_budget(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; COUNTED-LABEL: @above_budget(
; COUNTED-NOT: call hotspotcc void @jeandle.safepoint_poll
; COUNTED: ret void
