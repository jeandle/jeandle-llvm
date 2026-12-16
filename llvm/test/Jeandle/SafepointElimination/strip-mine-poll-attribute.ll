; RUN: opt -passes='loop-simplify,lcssa,loop-rotate,safepoint-poll-elimination<early>,safepoint-strip-mining<strip-mining>,safepoint-poll-elimination<after-strip-mining>' \
; RUN:   -S < %s 2>&1 | FileCheck %s

; The relocated outer backedge poll identifies the strip-mined nest.

declare hotspotcc void @jeandle.safepoint_poll()

define void @loop(i64 %n) "java-method" {
entry:
  br label %header

header:
  %iv = phi i64 [ 0, %entry ], [ %iv.next, %latch ]
  %cond = icmp slt i64 %iv, %n
  br i1 %cond, label %body, label %exit

body:
  %iv.next = add i64 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %iv.next) ]
  br label %latch

latch:
  br label %header

exit:
  ret void
}

!java-method-compilation = !{}

; CHECK:     call hotspotcc void @jeandle.safepoint_poll() #[[POLLATTR:[0-9]+]]
; CHECK:     attributes #[[POLLATTR]] = { "jeandle.strip-mined-poll" }
