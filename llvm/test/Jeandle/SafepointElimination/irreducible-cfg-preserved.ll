; RUN: opt -passes='safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -S < %s | FileCheck %s
; RUN: opt -passes='verify<jeandle-safepoint-coverage>' \
; RUN:   -jeandle-verify-safepoint-coverage=warn -S < %s 2>&1 \
; RUN:   | FileCheck %s --check-prefix=VERIFY

; A natural loop (header H, latch LT) encloses an irreducible two-entry cycle
; A<->B. LoopInfo sees only the natural loop, so keep-one would walk the latch
; dominator chain, keep the header poll, and erase the cycle's polls — leaving
; a thread that spins in A<->B with no safepoint. All three polls must survive. The verifier
; checks that removing blocks which poll cuts every cycle in the CFG.

declare hotspotcc void @jeandle.safepoint_poll()

define void @irreducible_inner(i64 %n, i1 %c1, i1 %c2, i1 %c3) "java-method" gc "safepoint-in-loop-example" {
entry:
  br label %H

H:
  %iv = phi i64 [ 0, %entry ], [ %iv.next, %LT ]
  call hotspotcc void @jeandle.safepoint_poll()
  br i1 %c1, label %A, label %B

A:
  call hotspotcc void @jeandle.safepoint_poll()
  br i1 %c2, label %B, label %LT

B:
  call hotspotcc void @jeandle.safepoint_poll()
  br i1 %c3, label %A, label %LT

LT:
  %iv.next = add nsw i64 %iv, 1
  %cond = icmp slt i64 %iv.next, %n
  br i1 %cond, label %H, label %exit

exit:
  ret void
}

!java-method-compilation = !{}

; CHECK-LABEL: @irreducible_inner(
; CHECK:       H:
; CHECK:         call hotspotcc void @jeandle.safepoint_poll()
; CHECK:       A:
; CHECK:         call hotspotcc void @jeandle.safepoint_poll()
; CHECK:       B:
; CHECK:         call hotspotcc void @jeandle.safepoint_poll()

; VERIFY-NOT: SafepointCoverageVerifier:

; The counted loop before the two-entry cycle is a separate SCC. The
; finite loop inside it may be the only poll on one of the cycle's paths.
define void @isolated(i1 %direct, i1 %retry) "java-method" {
; CHECK-LABEL: @isolated(
; CHECK: counted:
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: dispatch:
; CHECK: contained:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: right:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
entry:
  br label %counted
counted:
  %i = phi i32 [0, %entry], [%next, %counted]
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp ult i32 %next, 12
  br i1 %more, label %counted, label %dispatch
dispatch:
  br i1 %direct, label %left, label %right
left:
  br label %contained
contained:
  %j = phi i32 [0, %left], [%inc, %contained]
  %inc = add nuw nsw i32 %j, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
  %repeat = icmp ult i32 %inc, 12
  br i1 %repeat, label %contained, label %right
right:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"() ]
  br i1 %retry, label %left, label %exit
exit:
  ret void
}
