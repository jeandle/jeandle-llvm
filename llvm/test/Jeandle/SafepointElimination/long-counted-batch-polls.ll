; RUN: opt -S -verify-each -passes='safepoint-poll-elimination<early>' -jeandle-loop-strip-mining-iter=0 %s | FileCheck %s --check-prefixes=CHECK,KEEP
; RUN: sed 's/i32 2}/i32 8}/' %s | opt -S -verify-each -passes='safepoint-poll-elimination<early>' -jeandle-loop-strip-mining-iter=0 | FileCheck %s --check-prefixes=CHECK,KEEP
; RUN: sed 's/i32 2}/i32 9}/' %s | opt -S -verify-each -passes='safepoint-poll-elimination<early>' -jeandle-loop-strip-mining-iter=0 | FileCheck %s --check-prefixes=CHECK,DROP

; Nine iterations take eight backedges. Only a limit of at least nine
; lets the outer poll cover the entire batch.
; CHECK-LABEL: define void @marked(
; CHECK: inner:
; KEEP: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
; DROP-NOT: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #[[OUTER:[0-9]+]] [ "deopt"() ]
; CHECK: attributes #[[OUTER]] = { "jeandle.strip-mined-poll" }

declare hotspotcc void @jeandle.safepoint_poll()

define void @marked(ptr %out) "java-method" {
entry:
  %end = add nsw i64 0, 9
  br label %outer
outer:
  br label %inner
inner:
  %iv = phi i64 [ 0, %outer ], [ %next, %inner ]
  store volatile i64 %iv, ptr %out
  %next = add nsw i64 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %more = icmp slt i64 %next, %end
  br i1 %more, label %inner, label %latch, !llvm.loop !0
latch:
  call hotspotcc void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"() ]
  br label %outer
}

!0 = distinct !{!0, !1}
!1 = !{!"jeandle.long.counted.inner", i32 2}
!java-method-compilation = !{}
