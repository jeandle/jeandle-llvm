; RUN: opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output %s 2>&1 | FileCheck %s
; RUN: sed 's/i64 %word, 1/i64 %word, 2/' %s | opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output 2>&1 | FileCheck %s --check-prefix=MASK
; RUN: sed '/"deopt"(i32 12)/d' %s | opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output 2>&1 | FileCheck %s --check-prefix=PARTIAL

declare hotspotcc void @safepoint_handler(ptr)

; The poll between batches belongs to the outer loop. Its slow path is
; part of the same poll and must not count twice. Neither an unrelated TLS
; read nor a low-bit test without a handler is a poll word.
; CHECK: batched: loop outer: {{.*}}polls=1, {{.*}}nested-polls=0, unknown-poll-words=0
; CHECK: batched: loop inner: {{.*}}polls=0, {{.*}}nested-polls=0, unknown-poll-words=0
define void @batched(ptr addrspace(2) %tls, ptr addrspace(2) %flags, i1 %again) {
entry:
  br label %outer
outer:
  br label %inner
inner:
  %unused = load volatile i64, ptr addrspace(2) inttoptr (i64 248 to ptr addrspace(2))
  %flag = load volatile i64, ptr addrspace(2) %flags
  %more = trunc i64 %flag to i1
  br i1 %more, label %inner, label %poll
poll:
  %word = load volatile i64, ptr addrspace(2) %tls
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

; A lowered poll can be nested. A TLS load testing the wrong bit
; remains unclassified even if the successor calls the handler.
; CHECK: nested: loop outer: {{.*}}polls=1, {{.*}}nested-polls=1, unknown-poll-words=1
; CHECK: nested: loop inner: {{.*}}polls=1, {{.*}}nested-polls=0, unknown-poll-words=0
define void @nested(ptr addrspace(2) %tls, i1 %more) {
entry:
  br label %outer
outer:
  br label %inner
inner:
  %word = load volatile i64, ptr addrspace(2) %tls
  %armed = trunc i64 %word to i1
  br i1 %armed, label %slow, label %next
slow:
  call hotspotcc void @safepoint_handler(ptr null) [ "deopt"() ]
  br label %next
next:
  br i1 %more, label %inner, label %poll
poll:
  %flag = load volatile i32, ptr addrspace(2) %tls
  %other = load volatile i64, ptr addrspace(2) %tls
  %bits = and i64 %other, 2
  %none = icmp eq i64 %bits, 0
  br i1 %none, label %outer, label %wrong
wrong:
  call hotspotcc void @safepoint_handler(ptr null) [ "deopt"() ]
  br label %outer
}

; O3 can hoist the common volatile load and request test ahead of dispatch
; while the handlers retain their distinct deopt states. A wrong mask or a
; missing handler on one arm leaves just one unclassified word.
; CHECK: shared: loop loop: {{.*}}polls=1, {{.*}}nested-polls=0, unknown-poll-words=0
; MASK: shared: loop loop: {{.*}}polls=0, {{.*}}nested-polls=0, unknown-poll-words=1
; PARTIAL: shared: loop loop: {{.*}}polls=0, {{.*}}nested-polls=0, unknown-poll-words=1
define void @shared(ptr %flag) {
entry:
  br label %loop
loop:
  %again = load volatile i1, ptr %flag
  %word = load volatile i64, ptr addrspace(2) inttoptr (i64 48 to ptr addrspace(2))
  %bits = and i64 %word, 1
  %idle = icmp eq i64 %bits, 0
  br i1 %again, label %backedge, label %return
backedge:
  br i1 %idle, label %loop, label %slow
slow:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"(i32 12)]
  br label %loop
return:
  br i1 %idle, label %exit, label %slow.exit
slow.exit:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"(i32 16)]
  br label %exit
exit:
  ret void
}
