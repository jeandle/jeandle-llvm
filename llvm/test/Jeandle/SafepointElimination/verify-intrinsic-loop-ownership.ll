; RUN: opt -passes='java-operation-lower<phase=1>,function(simplifycfg,verify<jeandle-lowered-safepoint-coverage>)' -jeandle-loop-strip-mining-iter=32 -jeandle-verify-safepoint-coverage=warn -verify-each -disable-output %s 2>&1 | FileCheck %s --implicit-check-not=SafepointCoverageVerifier
; RUN: opt -passes='java-operation-lower<phase=1>,default<O3>,function(verify<jeandle-lowered-safepoint-coverage>)' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -verify-each -disable-output %s 2>&1 | FileCheck %s --implicit-check-not=SafepointCoverageVerifier
; CHECK: SafepointCoverageVerifier: loop with header 'outer' in function 'caller'
; CHECK: SafepointCoverageVerifier: loop with header '{{[^']+}}' in function 'constant_length'

; SimplifyCFG can merge a Java backedge into a scan's exit branch.
; O3 can subsequently split the branch or unroll the scan completely.
; The Java backedge must still be checked in all three cases.
define internal void @scan(ptr %p, i64 %n) "gc-leaf-function" "lower-phase"="1" {
entry:
  br label %scan
scan:
  %i = phi i64 [ 0, %entry ], [ %next, %scan ]
  store volatile i64 %i, ptr %p
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %scan, label %exit, !llvm.loop !0
exit:
  ret void
}

define void @caller(ptr %p, i64 %n) "java-method" {
entry:
  br label %outer
outer:
  store volatile i64 %n, ptr %p
  call void @scan(ptr %p, i64 %n)
  br label %outer
}

define void @constant_length(ptr %p) "java-method" {
entry:
  br label %outer
outer:
  %stop = load volatile i1, ptr %p
  br i1 %stop, label %exit, label %body
body:
  call void @scan(ptr %p, i64 4)
  br label %outer, !llvm.loop !2
exit:
  ret void
}

!java-method-compilation = !{}
!0 = distinct !{!0, !1}
!1 = !{!"jeandle.native.intrinsic.loop", i32 1}
!2 = distinct !{!2}
