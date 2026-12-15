; RUN: opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output %s
; RUN: sed 's/add i64 %iv, 7/add i64 %iv, 6/' %s | opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp eq i64 %low, 7/icmp eq i64 %low, 6/' %s | opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp eq i64 %last, %end/icmp eq ptr %%p, null/' %s | opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'main' in function 'inclusive_last_lane' has an uncovered backedge

declare i64 @llvm.umin.i64(i64, i64)

; The unrolled loop tests its last lane while advancing its header by eight.
; Its inclusive endpoint Base+Count accounts for Count+1 source iterations.
define void @inclusive_last_lane(i64 noundef %base, i64 noundef %length, ptr %p) "java-method" {
entry:
  %count = call i64 @llvm.umin.i64(i64 %length, i64 2147483644)
  %end = add i64 %base, %count
  %trips = add nuw nsw i64 %count, 1
  %rem = and i64 %trips, 7
  %low = and i64 %count, 7
  %skip = icmp eq i64 %low, 7
  br i1 %skip, label %join, label %prol

prol:
  %j = phi i64 [ %base, %entry ], [ %jn, %prol ]
  %k = phi i64 [ 0, %entry ], [ %kn, %prol ]
  %jn = add i64 %j, 1
  %kn = add i64 %k, 1
  store volatile i64 %j, ptr %p
  %done = icmp eq i64 %kn, %rem
  br i1 %done, label %join, label %prol, !llvm.loop !0

join:
  %start = phi i64 [ %base, %entry ], [ %jn, %prol ]
  %enough = icmp uge i64 %count, 7
  br i1 %enough, label %main, label %exit

main:
  %iv = phi i64 [ %start, %join ], [ %next, %main ]
  %last = add i64 %iv, 7
  %next = add i64 %iv, 8
  store volatile i64 %last, ptr %p
  %exit.now = icmp eq i64 %last, %end
  br i1 %exit.now, label %exit, label %main, !llvm.loop !2

exit:
  ret void
}

; An unsigned relational latch also exits at its aligned endpoint.
declare i64 @llvm.umax.i64(i64, i64)
define void @exclusive_group(i64 noundef %base, i64 noundef %length, ptr %p) "java-method" {
entry:
  %nonzero = call i64 @llvm.umax.i64(i64 %length, i64 1)
  %count = call i64 @llvm.umin.i64(i64 %nonzero, i64 2147483645)
  %end = add nuw nsw i64 %count, %base
  %rem = and i64 %count, 7
  %skip = icmp eq i64 %rem, 0
  br i1 %skip, label %join, label %prol

prol:
  %j = phi i64 [ %base, %entry ], [ %jn, %prol ]
  %k = phi i64 [ 0, %entry ], [ %kn, %prol ]
  %jn = add i64 %j, 1
  %kn = add i64 %k, 1
  store volatile i64 %j, ptr %p
  %done = icmp eq i64 %kn, %rem
  br i1 %done, label %join, label %prol, !llvm.loop !0

join:
  %start = phi i64 [ %base, %entry ], [ %jn, %prol ]
  %enough = icmp uge i64 %length, 8
  br i1 %enough, label %main, label %exit

main:
  %iv = phi i64 [ %start, %join ], [ %next, %main ]
  %next = add i64 %iv, 8
  store volatile i64 %iv, ptr %p
  %exit.now = icmp uge i64 %next, %end
  br i1 %exit.now, label %exit, label %main, !llvm.loop !2

exit:
  ret void
}

!0 = distinct !{!0, !1}
!1 = !{!"jeandle.long.counted.inner", i32 2147483645}
!2 = distinct !{!2, !1}
