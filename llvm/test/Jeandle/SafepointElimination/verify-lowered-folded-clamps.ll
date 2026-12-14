; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/i32 7100)/i32 7101)/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=OVER
; RUN: sed 's/i32 999)/i32 1000)/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=NEG
; RUN: sed 's/icmp ne i32 %base, 0/icmp ne i32 %base, 2/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BORROW
; RUN: sed 's/i64 1000)/i64 1001)/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=WIDE
; RUN: sed 's/trunc nuw i64 %next/trunc i64 %next/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=WRAP
; RUN: sed 's/br label %latch/br i1 %early, label %exit, label %latch/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=SIDE
; OVER: loop with header 'loop' in function 'offset_sub_sat' has an uncovered backedge
; NEG: loop with header 'loop' in function 'negative_chunk' has an uncovered backedge
; BORROW: loop with header 'loop' in function 'unsigned_sub_sat' has an uncovered backedge
; WIDE: loop with header 'loop' in function 'widened' has an uncovered backedge
; WRAP: loop with header 'loop' in function 'wide_stride' has an uncovered backedge
; SIDE: loop with header 'loop' in function 'wide_stride' has an uncovered backedge

declare i32 @llvm.usub.sat.i32(i32, i32)
declare i32 @llvm.umin.i32(i32, i32)
declare i32 @llvm.umax.i32(i32, i32)
declare i64 @llvm.smin.i64(i64, i64)

define void @offset_sub_sat(i32 noundef %base) "java-method" {
entry:
  %sat = call i32 @llvm.usub.sat.i32(i32 %base, i32 7100)
  %bound = add nuw nsw i32 %sat, 100
  br label %loop
loop:
  %i = phi i32 [%base, %entry], [%next, %loop]
  %next = add nsw i32 %i, -7
  %again = icmp sgt i32 %next, %bound
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

define void @negative_chunk(i32 noundef %base) "java-method" {
entry:
  %chunk = call i32 @llvm.umin.i32(i32 %base, i32 999)
  %neg = xor i32 %chunk, -1
  %bound = add nsw i32 %base, %neg
  br label %loop
loop:
  %i = phi i32 [%base, %entry], [%next, %loop]
  %next = add nsw i32 %i, -1
  %again = icmp sgt i32 %next, %bound
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

define void @unsigned_sub_sat(i32 noundef %base) "java-method" {
entry:
  %positive = icmp ne i32 %base, 0
  %bound = call i32 @llvm.usub.sat.i32(i32 %base, i32 1000)
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [%base, %entry], [%next, %loop]
  %next = add i32 %i, -1
  %again = icmp ugt i32 %next, %bound
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

define void @widened(i32 noundef %base, i64 noundef %distance) "java-method" {
entry:
  %start = zext nneg i32 %base to i64
  %clamped = call i64 @llvm.smin.i64(i64 %distance, i64 1000)
  %small = trunc nuw nsw i64 %clamped to i32
  %chunk = call i32 @llvm.umax.i32(i32 %small, i32 1)
  %end = add nuw nsw i32 %chunk, %base
  %bound = zext nneg i32 %end to i64
  br label %loop
loop:
  %i = phi i64 [%start, %entry], [%next, %loop]
  %next = add nuw nsw i64 %i, 1
  %again = icmp samesign ult i64 %next, %bound
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

define void @wide_stride(i32 noundef %base, i32 noundef %distance, i1 %early) "java-method" {
entry:
  %start = zext nneg i32 %base to i64
  %chunk = call i32 @llvm.umin.i32(i32 %distance, i32 2000)
  %bound = add nuw nsw i32 %chunk, %base
  br label %loop
loop:
  %i = phi i64 [%start, %entry], [%next, %latch]
  %next = add nuw nsw i64 %i, 2
  br label %latch
latch:
  %index = trunc nuw i64 %next to i32
  %again = icmp sgt i32 %bound, %index
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
