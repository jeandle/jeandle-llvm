; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/%i, 3/%i, 2/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/%c1 = icmp eq i64 %one, %end/%c1 = icmp eq i64 %one, %other/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/i32 %%start, i32 %length/i32 %length, i32 %length/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/i32 noundef %length/i32 %length/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'loop' in function 'lanes' has an uncovered backedge

declare i32 @llvm.umax.i32(i32, i32)

; Unrolling retains an independent array-range exit on every lane. The
; unroll counter alone has an unknown, potentially unreachable target.
define void @lanes(i32 noundef %start, i32 noundef %length, i64 %other, i64 %limit) "java-method" {
entry:
  %wide = zext i32 %start to i64
  %target = call i32 @llvm.umax.i32(i32 %start, i32 %length)
  %end = zext i32 %target to i64
  br label %loop
loop:
  %i = phi i64 [%wide, %entry], [%next, %latch]
  %ticks = phi i64 [0, %entry], [%tn, %latch]
  %c0 = icmp eq i64 %i, %end
  br i1 %c0, label %exit, label %second
second:
  %one = add i64 %i, 1
  %c1 = icmp eq i64 %one, %end
  br i1 %c1, label %exit, label %third
third:
  %two = add i64 %i, 2
  %c2 = icmp eq i64 %two, %end
  br i1 %c2, label %exit, label %fourth
fourth:
  %three = add i64 %i, 3
  %c3 = icmp eq i64 %three, %end
  br i1 %c3, label %exit, label %latch
latch:
  %next = add i64 %i, 4
  %tn = add i64 %ticks, 4
  %done = icmp eq i64 %tn, %limit
  br i1 %done, label %exit, label %loop
exit:
  ret void
}
!java-method-compilation = !{}
