; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed -e 's/i32 noundef %end)/i32 noundef %end, i32 noundef range(i32 0, -2147483648) %length)/' -e 's/icmp sge i32 %begin, 0/icmp ult i32 %begin, %length/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -disable-output
; RUN: sed 's/icmp sge i32 %begin, 0/icmp sge i32 %begin, -1/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp slt i32/icmp sle i32/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp ugt i64 %rev, -8/icmp ugt i64 %rev, -7/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'body' in function 'distance' has an uncovered backedge

define void @distance(i32 noundef %begin, i32 noundef %end) "java-method" {
entry:
  %ordered = icmp slt i32 %begin, %end
  br i1 %ordered, label %check, label %exit
check:
  %valid = icmp sge i32 %begin, 0
  br i1 %valid, label %size, label %exit
size:
  %lo = zext i32 %begin to i64
  %hi = zext i32 %end to i64
  %count = sub nsw i64 %hi, %lo
  %rev = sub nsw i64 %lo, %hi
  %short = icmp ugt i64 %rev, -8
  br i1 %short, label %exit, label %ph
ph:
  %limit = and i64 %count, -8
  br label %body
body:
  %i = phi i64 [0, %ph], [%next, %body]
  %next = add i64 %i, 8
  %done = icmp eq i64 %next, %limit
  br i1 %done, label %exit, label %body, !llvm.loop !0
exit:
  ret void
}
!0 = distinct !{!0, !1}
!1 = !{!"jeandle.int.counted", i32 1}
!java-method-compilation = !{}
