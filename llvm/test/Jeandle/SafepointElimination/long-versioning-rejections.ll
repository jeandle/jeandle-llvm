; RUN: opt -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning,jeandle-long-counted-loop,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -verify-each -S %s | FileCheck %s

declare hotspotcc void @jeandle.safepoint_poll()

; The guard proves arithmetic safety, but a write following the poll still
; prevents its relocation to a batch boundary.
; CHECK-LABEL: define void @write_after_poll(
; CHECK-NOT: loop_limit
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK-NEXT: store volatile
; CHECK-NOT: loop_limit
; CHECK: ret void
define void @write_after_poll(i64 noundef %start, i64 noundef %limit, ptr %out) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %next, %loop ]
  %next = add i64 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  store volatile i64 %i, ptr %out
  %again = icmp sle i64 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

; The current induction value does not have a corresponding next value
; available at the batch exit.
; CHECK-LABEL: define i64 @current_iv(
; CHECK-NOT: loop_limit
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK-NOT: loop_limit
; CHECK: ret i64
define i64 @current_iv(i64 noundef %start, i64 noundef %limit) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %next, %loop ]
  %next = add i64 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %again = icmp sle i64 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  %last = phi i64 [ %i, %loop ]
  ret i64 %last
}

; CHECK-LABEL: define i64 @next_iv(
; CHECK: loop_limit.no_wrap
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
define i64 @next_iv(i64 noundef %start, i64 noundef %limit) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %next, %loop ]
  %next = add i64 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %again = icmp sle i64 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  %last = phi i64 [ %next, %loop ]
  ret i64 %last
}

!java-method-compilation = !{}
