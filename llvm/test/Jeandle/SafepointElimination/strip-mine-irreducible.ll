; RUN: opt -verify-each -passes='loop-simplify,lcssa,safepoint-poll-elimination<early>,safepoint-strip-mining,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>,verify<cycles>,verify<domtree>,verify<loops>,verify<memoryssa>' -S %s | FileCheck %s
; RUN: sed -e 's/add nuw nsw i32/add i32/g' -e 's/icmp slt i32/icmp sle i32/g' %s > %t
; RUN: opt -verify-each -passes='loop-simplify,lcssa,safepoint-strip-mining<inclusive-loop-versioning>,safepoint-strip-mining' -S %t | FileCheck %s --check-prefixes=INCLUSIVE,VERSION
; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=0 -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning,safepoint-poll-elimination<early>' -S %t | FileCheck %s --check-prefixes=ZERO,VERSION

declare hotspotcc void @jeandle.safepoint_poll()

; The two-entry cycle must keep both polls. Its successors form independent
; natural loops, one with a counted exit and one with a data-dependent exit.
; CHECK-LABEL: @separate(
; CHECK: a:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 1) ]
; CHECK: b:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 2) ]
; CHECK: counted:
; CHECK-NOT: @jeandle.safepoint_poll
; CHECK: br i1 %more, label %counted, label %counted.outer.latch
; CHECK: walk:
; CHECK: %batch.tick = phi i64
; CHECK: counted.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #{{[0-9]+}} [ "deopt"(i32 %outer.iv.next) ]
; CHECK: walk.batch.poll:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #{{[0-9]+}} [ "deopt"(i32 3) ]
;
; With an inclusive limit the same independent loop may be versioned.
; Keep the original polling state in the potentially wrapping slow path.
; VERSION-LABEL: @separate(
; INCLUSIVE: %inclusive.no_wrap =
; INCLUSIVE: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next.inclusive.slow) ]
; INCLUSIVE: counted.outer.latch:
; ZERO: %loop_limit.no_wrap =
; ZERO: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow) ]
; ZERO: counted:
; ZERO-NOT: @jeandle.safepoint_poll
; ZERO: br i1 %more, label %counted
define void @separate(ptr %flag, i1 %choose, i32 %n) "java-method" {
entry:
  br i1 %choose, label %a, label %b
a:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 1) ]
  %again = load volatile i1, ptr %flag
  br i1 %again, label %b, label %pre
b:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 2) ]
  %retry = load volatile i1, ptr %flag
  br i1 %retry, label %a, label %pre
pre:
  br label %counted
counted:
  %i = phi i32 [0, %pre], [%next, %counted]
  store volatile i32 %i, ptr %flag
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %counted, label %between
between:
  br label %walk
walk:
  %cont = load volatile i1, ptr %flag
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 3) ]
  br i1 %cont, label %walk, label %exit
exit:
  ret void
}

; The natural loop can supply the only poll on an irreducible cycle.
; CHECK-LABEL: @contained(
; CHECK-NOT: .outer
; CHECK-NOT: batch
; CHECK: loop:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
; CHECK: br i1 %more, label %loop, label %after
; CHECK-NOT: .outer
; CHECK-NOT: batch
; CHECK: ret void
; VERSION-LABEL: @contained(
; VERSION-NOT: no_wrap
; VERSION: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
; VERSION: ret void
define void @contained(ptr %flag, i1 %choose, i32 %n) "java-method" {
entry:
  br i1 %choose, label %left, label %right
left:
  br label %loop
loop:
  %i = phi i32 [0, %left], [%next, %loop]
  store volatile i32 %i, ptr %flag
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %after
after:
  br label %right
right:
  %retry = load volatile i1, ptr %flag
  br i1 %retry, label %left, label %exit
exit:
  ret void
}
