; RUN: opt -verify-each -passes='loop-simplify,lcssa,safepoint-strip-mining,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>' -S %s | FileCheck %s

declare hotspotcc void @jeandle.safepoint_poll()

; A short profiled walk still has no proven bound. Keep its original poll.
; CHECK-LABEL: @short_walk(
; CHECK-NOT: batch
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(ptr %next) ]
; CHECK-NEXT: br i1 %more, label %loop, label %exit, !prof
define void @short_walk(ptr %p) "java-method" {
entry:
  br label %loop
loop:
  %q = phi ptr [%p, %entry], [%next, %loop]
  %next = load ptr, ptr %q
  %more = icmp ne ptr %next, null
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(ptr %next) ]
  br i1 %more, label %loop, label %exit, !prof !0
exit:
  ret void
}

; The volatile load after the poll would require cloning. Test the opposite
; branch polarity and both sides of the 16-trip threshold.
; CHECK-LABEL: @clone_cost(
; CHECK-NOT: batch
; CHECK: short:
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 1) ]
; CHECK-NEXT: %done = load volatile i1
; CHECK-NEXT: br i1 %done, label %between, label %short, !prof
; CHECK: long.fast:
; CHECK: %batch.tick = phi i64
; CHECK: long:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 2) ]
define void @clone_cost(ptr %flag) "java-method" {
entry:
  br label %short
short:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 1) ]
  %done = load volatile i1, ptr %flag
  br i1 %done, label %between, label %short, !prof !1
between:
  br label %long
long:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 2) ]
  %stop = load volatile i1, ptr %flag
  br i1 %stop, label %exit, label %long, !prof !2
exit:
  ret void
}

; A prediction hint supplies no execution counts.
; CHECK-LABEL: @hint(
; CHECK: %batch.tick = phi i64
; CHECK: loop.batch.poll:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
define void @hint(ptr %flag) "java-method" {
entry:
  br label %loop
loop:
  %more = load volatile i1, ptr %flag
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"() ]
  br i1 %more, label %loop, label %exit, !prof !3
exit:
  ret void
}

!0 = !{!"branch_weights", i32 1, i32 999}
!1 = !{!"branch_weights", i32 1, i32 14}
!2 = !{!"branch_weights", i32 1, i32 15}
!3 = !{!"branch_weights", !"expected", i32 1, i32 999}
