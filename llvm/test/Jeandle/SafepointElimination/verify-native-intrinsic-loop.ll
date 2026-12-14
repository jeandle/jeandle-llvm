; RUN: opt -passes='java-operation-lower<phase=1>,function(verify<jeandle-lowered-safepoint-coverage>)' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -verify-each -disable-output %s 2>&1 | FileCheck %s --implicit-check-not=SafepointCoverageVerifier
; RUN: opt -passes='java-operation-lower<phase=1>,function(verify<jeandle-lowered-safepoint-coverage>)' -jeandle-loop-strip-mining-iter=32 -jeandle-verify-safepoint-coverage=warn -verify-each -disable-output %s 2>&1 | FileCheck %s --implicit-check-not=SafepointCoverageVerifier
; CHECK: SafepointCoverageVerifier: loop with header 'outer' in function 'uncovered' has an uncovered backedge

; CHECK: SafepointCoverageVerifier: loop with header 'outer' in function 'shared_latch' has an uncovered backedge

; The scan terminates at the supplied length, independent of the Java poll
; interval. Its backedge is internal to the leaf, not a poll for its caller.
define internal i32 @scan(ptr %p, i64 %n) "gc-leaf-function" "lower-phase"="1" {
entry:
  br label %scan
scan:
  %i = phi i64 [ 0, %entry ], [ %next, %scan ]
  %addr = getelementptr i32, ptr %p, i64 %i
  %v = load i32, ptr %addr
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %scan, label %exit, !llvm.loop !0
exit:
  ret i32 %v
}

define void @short_parent(ptr %p, i64 %n, ptr %out) "java-method" {
entry:
  br label %outer
outer:
  %i = phi i32 [ 0, %entry ], [ %next, %outer ]
  %v = call i32 @scan(ptr %p, i64 %n)
  store volatile i32 %v, ptr %out
  %next = add nsw i32 %i, 1
  %more = icmp slt i32 %next, 32
  br i1 %more, label %outer, label %exit
exit:
  ret void
}

define void @uncovered(ptr %p, i64 %n) "java-method" {
entry:
  br label %outer
outer:
  %v = call i32 @scan(ptr %p, i64 %n)
  %more = icmp ne i32 %v, 0
  br i1 %more, label %outer, label %exit
exit:
  ret void
}

; The scan exit also branches to the Java header. The annotation belongs
; to the loop that directly owns the latch.
define void @shared_latch(i64 %n, ptr %out) "java-method" {
entry:
  br label %outer
outer:
  store volatile i64 %n, ptr %out
  br label %scan
scan:
  %i = phi i64 [ 0, %outer ], [ %next, %scan ]
  store volatile i64 %i, ptr %out
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %scan, label %outer, !llvm.loop !0
}

!java-method-compilation = !{}
!0 = distinct !{!0, !1}
!1 = !{!"jeandle.native.intrinsic.loop", i32 1}
