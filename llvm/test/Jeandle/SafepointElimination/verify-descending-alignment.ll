; RUN: opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output %s
; RUN: sed 's/add nsw i32 %iv, -7/add nsw i32 %iv, -6/' %s | opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp eq i32 %low, 7/icmp eq i32 %low, 6/' %s | opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/add nsw i32 %j, -1/add nsw i32 %j, -2/' %s | opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp uge i32 %n, 7/icmp uge i32 %n, 6/' %s | opt -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -passes='verify<jeandle-lowered-safepoint-coverage>' -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'main' in function 'reverse' has an uncovered backedge

; Count down from n to zero inclusive. The prologue consumes (n + 1) % 8,
; and the main loop exits on the last lane, one before its next header.
define void @reverse(i32 noundef %n, ptr %out) "java-method" {
entry:
  %negative = icmp slt i32 %n, 0
  br i1 %negative, label %exit, label %dispatch
dispatch:
  %trips = add nuw i32 %n, 1
  %rem = and i32 %trips, 7
  %low = and i32 %n, 7
  %skip = icmp eq i32 %low, 7
  br i1 %skip, label %join, label %prol
prol:
  %j = phi i32 [%n, %dispatch], [%jn, %prol]
  %k = phi i32 [0, %dispatch], [%kn, %prol]
  %jn = add nsw i32 %j, -1
  %kn = add i32 %k, 1
  store volatile i32 %j, ptr %out
  %done = icmp eq i32 %kn, %rem
  br i1 %done, label %join, label %prol
join:
  %start = phi i32 [%n, %dispatch], [%jn, %prol]
  %enough = icmp uge i32 %n, 7
  br i1 %enough, label %main, label %exit
main:
  %iv = phi i32 [%start, %join], [%next, %main]
  %last = add nsw i32 %iv, -7
  %next = add nsw i32 %iv, -8
  store volatile i32 %last, ptr %out
  %exit.now = icmp eq i32 %last, 0
  br i1 %exit.now, label %exit, label %main, !llvm.loop !0
exit:
  ret void
}

define void @widened_reverse(i32 noundef %count, ptr %out) "java-method" {
entry:
  %negative = icmp slt i32 %count, 0
  br i1 %negative, label %exit, label %dispatch
dispatch:
  %n = zext nneg i32 %count to i64
  %trips = add nuw i64 %n, 1
  %rem = and i64 %trips, 7
  %low = and i64 %n, 7
  %skip = icmp eq i64 %low, 7
  br i1 %skip, label %join, label %prol
prol:
  %j = phi i64 [%n, %dispatch], [%jn, %prol]
  %k = phi i64 [0, %dispatch], [%kn, %prol]
  %jn = add nsw i64 %j, -1
  %kn = add i64 %k, 1
  store volatile i64 %j, ptr %out
  %done = icmp eq i64 %kn, %rem
  br i1 %done, label %join, label %prol
join:
  %start = phi i64 [%n, %dispatch], [%jn, %prol]
  %enough = icmp uge i32 %count, 7
  br i1 %enough, label %main, label %exit
main:
  %iv = phi i64 [%start, %join], [%next, %main]
  %last = add nsw i64 %iv, -7
  %next = add nsw i64 %iv, -8
  store volatile i64 %last, ptr %out
  %exit.now = icmp eq i64 %last, 0
  br i1 %exit.now, label %exit, label %main, !llvm.loop !0
exit:
  ret void
}

!0 = distinct !{!0, !1}
!1 = !{!"jeandle.int.counted", i32 1}
!java-method-compilation = !{}
