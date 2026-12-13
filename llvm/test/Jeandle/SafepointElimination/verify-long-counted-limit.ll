; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output %s 2>&1 | FileCheck %s
; RUN: sed 's/add nsw i64 0, 9/sub nsw i64 0, -9/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/i64/i32/g' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: opt -passes='verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output %s 2>&1 | FileCheck %s --check-prefix=EARLY
; RUN: sed 's/i32 2}/i32 9}/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -disable-output
; CHECK: loop with header 'loop' in function 'lowered' has an uncovered backedge
; CHECK: loop with header 'inner' in function 'marked' has an uncovered backedge
; EARLY: loop with header 'inner' in function 'marked' has an uncovered backedge

; The recorded batch limit also constrains a clamp recognized from base +
; distance. The stride alone would allow more than two iterations. Narrowing
; the induction variable must preserve the batch limit too.
define void @lowered(ptr %out) "java-method" {
entry:
  %end = add nsw i64 0, 9
  br label %loop
loop:
  %iv = phi i64 [ 0, %entry ], [ %next, %loop ]
  store volatile i64 %iv, ptr %out
  %next = add nsw i64 %iv, 1
  %more = icmp slt i64 %next, %end
  br i1 %more, label %loop, label %exit, !llvm.loop !0
exit:
  ret void
}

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
  %more = icmp slt i64 %next, %end
  br i1 %more, label %inner, label %latch, !llvm.loop !2
latch:
  call hotspotcc void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"() ]
  br label %outer
}

!0 = distinct !{!0, !1}
!1 = !{!"jeandle.long.counted.inner", i32 2}
!2 = distinct !{!2, !1}
!java-method-compilation = !{}
