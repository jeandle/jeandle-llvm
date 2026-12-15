; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=8 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/icmp eq i64 %dist, 2/icmp eq i64 %dist, 3/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=8 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp slt i32 %first/icmp sle i32 %first/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=8 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/i64 %rem, i64 8/i64 %rem, i64 9/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=8 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp sgt i64 %dist, 1/icmp sgt i64 %dist, 2/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=8 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=FULL
; CHECK: loop with header 'loop' in function 'partial' has an uncovered backedge
; FULL: loop with header 'loop' in function 'full' has an uncovered backedge

declare i64 @llvm.smax.i64(i64, i64)
declare i64 @llvm.umin.i64(i64, i64)
declare i32 @llvm.smax.i32(i32, i32)

define void @partial(i32 noundef %base, i64 noundef %dist) "java-method" {
entry:
  %rem = call i64 @llvm.smax.i64(i64 %dist, i64 0)
  %cap = call i64 @llvm.umin.i64(i64 %rem, i64 8)
  %chunk = trunc nuw nsw i64 %cap to i32
  %end = add i32 %base, %chunk
  %first = add i32 %base, 1
  %stop = call i32 @llvm.smax.i32(i32 %end, i32 %first)
  %more = icmp slt i32 %first, %end
  br i1 %more, label %two, label %exit
two:
  %done2 = icmp eq i64 %dist, 2
  br i1 %done2, label %exit, label %three
three:
  %start = add nsw i32 %base, 3
  %done3 = icmp eq i64 %dist, 3
  br i1 %done3, label %exit, label %loop
loop:
  %i = phi i32 [%start, %three], [%next, %loop]
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %stop
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; When both iterations have been peeled, the original loop is unreachable.
define void @full(i32 noundef %base, i64 noundef %dist) "java-method" {
entry:
  %rem = call i64 @llvm.smax.i64(i64 %dist, i64 0)
  %cap = call i64 @llvm.umin.i64(i64 %rem, i64 2)
  %chunk = trunc nuw nsw i64 %cap to i32
  %end = add i32 %base, %chunk
  %first = add i32 %base, 1
  %stop = call i32 @llvm.smax.i32(i32 %end, i32 %first)
  %more = icmp slt i32 %first, %end
  br i1 %more, label %two, label %exit
two:
  %start = add nsw i32 %base, 2
  %done2 = icmp sgt i64 %dist, 1
  br i1 %done2, label %exit, label %loop
loop:
  %i = phi i32 [%start, %two], [%next, %loop]
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %stop
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

!java-method-compilation = !{}
