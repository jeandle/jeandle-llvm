; RUN: opt -passes='safepoint-poll-elimination<after-strip-mining>,verify<loops>,verify<domtree>' -jeandle-loop-strip-mining-iter=1000 -verify-each -S %s | FileCheck %s
; RUN: opt -passes='safepoint-poll-elimination<early>' -jeandle-loop-strip-mining-iter=0 -verify-each -S %s | FileCheck %s
;
; Failure to prove coverage in a separate top-level loop must not veto
; deletion in a bounded loop. Do not partially apply a failed tree's plan.

declare hotspotcc void @jeandle.safepoint_poll()

; CHECK-LABEL: @independent(
; CHECK: other:
; CHECK: load volatile
; CHECK: short:
; CHECK: store volatile
; CHECK-NOT: call
; CHECK: ret void
define void @independent(ptr %p, i1 %flag) "java-method" {
entry:
  br i1 %flag, label %other, label %short
other:
  %x = load volatile i32, ptr %p
  %loop = icmp ne i32 %x, 0
  br i1 %loop, label %other, label %exit
short:
  %i = phi i32 [ 0, %entry ], [ %next, %short ]
  store volatile i32 %i, ptr %p
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll()
  %again = icmp ult i32 %next, 8
  br i1 %again, label %short, label %exit
exit:
  ret void
}

; CHECK-LABEL: @dependent(
; CHECK: short:
; CHECK: store volatile
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: ret void
define void @dependent(ptr %p) "java-method" {
entry:
  br label %outer
outer:
  %x = load volatile i32, ptr %p
  %skip = icmp eq i32 %x, 0
  br i1 %skip, label %latch, label %short
short:
  %i = phi i32 [ 0, %outer ], [ %next, %short ]
  store volatile i32 %i, ptr %p
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll()
  %again = icmp ult i32 %next, 8
  br i1 %again, label %short, label %latch
latch:
  %done = icmp slt i32 %x, 0
  br i1 %done, label %exit, label %outer
exit:
  ret void
}
