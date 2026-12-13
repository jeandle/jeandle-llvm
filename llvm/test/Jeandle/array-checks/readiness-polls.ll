; RUN: opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output %s 2>&1 | FileCheck %s

declare hotspotcc void @safepoint_handler(ptr)

; The poll between batches belongs to the outer loop. Its slow path is
; part of the same poll and must not count twice.
; CHECK: batched: loop outer: {{.*}}polls=1, {{.*}}nested-polls=0, unknown-poll-words=0
; CHECK: batched: loop inner: {{.*}}polls=0, {{.*}}nested-polls=0, unknown-poll-words=0
define void @batched(ptr addrspace(2) %tls, i1 %more, i1 %again) {
entry:
  br label %outer
outer:
  br label %inner
inner:
  br i1 %more, label %inner, label %poll
poll:
  %word = load volatile i64, ptr addrspace(2) %tls, !jeandle.poll.word !0
  %bits = and i64 %word, 1
  %none = icmp eq i64 %bits, 0
  br i1 %none, label %latch, label %slow
slow:
  call hotspotcc void @safepoint_handler(ptr null) [ "deopt"() ]
  br label %latch
latch:
  br i1 %again, label %outer, label %exit
exit:
  ret void
}

; A lowered poll can be nested. A tagged load testing the wrong bit
; remains unclassified even if the successor calls the handler.
; CHECK: nested: loop outer: {{.*}}polls=1, {{.*}}nested-polls=1, unknown-poll-words=1
; CHECK: nested: loop inner: {{.*}}polls=1, {{.*}}nested-polls=0, unknown-poll-words=0
define void @nested(ptr addrspace(2) %tls, i1 %more) {
entry:
  br label %outer
outer:
  br label %inner
inner:
  %word = load volatile i64, ptr addrspace(2) %tls, !jeandle.poll.word !0
  %armed = trunc i64 %word to i1
  br i1 %armed, label %slow, label %next
slow:
  call hotspotcc void @safepoint_handler(ptr null) [ "deopt"() ]
  br label %next
next:
  br i1 %more, label %inner, label %poll
poll:
  %other = load volatile i64, ptr addrspace(2) %tls, !jeandle.poll.word !0
  %bits = and i64 %other, 2
  %none = icmp eq i64 %bits, 0
  br i1 %none, label %outer, label %wrong
wrong:
  call hotspotcc void @safepoint_handler(ptr null) [ "deopt"() ]
  br label %outer
}

!0 = !{i64 1}
