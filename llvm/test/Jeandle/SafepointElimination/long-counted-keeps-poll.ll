; RUN: opt -passes='safepoint-poll-elimination' \
; RUN:   -jeandle-loop-strip-mining-iter=0 -S < %s | FileCheck %s

; An i64 induction with an arbitrary runtime limit can exceed the int
; counted-loop budget. Keep its backedge poll when strip mining is off.

declare hotspotcc void @jeandle.safepoint_poll()

define void @long_counted_keeps_poll(i64 %n) "java-method" {
entry:
  br label %loop.header

loop.header:
  %iv = phi i64 [ 0, %entry ], [ %iv.next, %loop.header ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %iv) ]
  %iv.next = add nsw i64 %iv, 1
  %exit.cond = icmp slt i64 %iv.next, %n
  br i1 %exit.cond, label %loop.header, label %exit

exit:
  ret void
}

!java-method-compilation = !{}

; CHECK-LABEL: @long_counted_keeps_poll(
; CHECK:      call hotspotcc void @jeandle.safepoint_poll()
