; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn %s 2>&1 | FileCheck %s --allow-empty --check-prefix=VALID
; RUN: sed 's/icmp slt/icmp sle/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/zext nneg/zext/g' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/%iv, 1/%iv, 2/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/, !llvm.loop !0//' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; VALID-NOT: SafepointCoverageVerifier:
; CHECK: loop with header 'loop' in function 'remainder' has an uncovered backedge

; A checked IRCE remainder can have a narrow entry guard but a widened
; equality latch. The preheader is reached only on the ordered edge.
define void @remainder(i32 noundef %start, i32 noundef %end, i32 noundef %stop) "java-method" {
entry:
  %enter = icmp slt i32 %start, %end
  br i1 %enter, label %ph, label %exit
ph:
  %first = zext nneg i32 %start to i64
  %last = zext nneg i32 %end to i64
  %early = zext i32 %stop to i64
  br label %loop
loop:
  %iv = phi i64 [ %first, %ph ], [ %next, %body ]
  %break = icmp eq i64 %iv, %early
  br i1 %break, label %exit, label %body
body:
  %next = add nuw nsw i64 %iv, 1
  %done = icmp eq i64 %next, %last
  br i1 %done, label %exit, label %loop, !llvm.loop !0
exit:
  ret void
}

!0 = distinct !{!0, !1}
!1 = !{!"jeandle.int.counted", i32 1}
!java-method-compilation = !{}
