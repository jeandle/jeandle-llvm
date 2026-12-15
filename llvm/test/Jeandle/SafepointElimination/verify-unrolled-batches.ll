; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/i32 %diff, 7/i32 %diff, 6/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD0
; BAD0: loop with header 'loop' in function 'descending_main' has an uncovered backedge
; RUN: sed 's/icmp sgt i32 %base/icmp sge i32 %base/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD1
; BAD1: loop with header 'loop' in function 'descending_checked' has an uncovered backedge
; RUN: sed 's/1016/504/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD2
; BAD2: loop with header 'loop' in function 'ascending_main' has an uncovered backedge
; RUN: sed 's/%%start = zext i32 %base/%%start = zext i32 %limit/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD3
; BAD3: loop with header 'loop' in function 'widened_pre' has an uncovered backedge
; RUN: sed 's/icmp ult i32 %base/icmp ule i32 %base/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD4
; BAD4: loop with header 'loop' in function 'clamped_post' has an uncovered backedge

declare i32 @llvm.umin.i32(i32, i32)
declare i32 @llvm.umax.i32(i32, i32)
declare i32 @llvm.smin.i32(i32, i32)
declare i32 @llvm.uadd.sat.i32(i32, i32)

define void @descending_main(i32 noundef %base, i32 noundef %limit) "java-method" {
entry:
  %low = call i32 @llvm.smin.i32(i32 %base, i32 %limit)
  %diff = sub i32 %base, %low
  %cap = call i32 @llvm.umin.i32(i32 %diff, i32 999)
  %visits = add nuw nsw i32 %cap, 1
  %wide = zext nneg i32 %visits to i64
  %short = icmp ult i32 %diff, 7
  br i1 %short, label %exit, label %ph
ph:
  %aligned = and i64 %wide, 2040
  br label %loop
loop:
  %i = phi i64 [0, %ph], [%next, %loop]
  %next = add i64 %i, 8
  %done = icmp eq i64 %next, %aligned
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @descending_checked(i32 noundef %base, i32 noundef %limit) "java-method" {
entry:
  %low = call i32 @llvm.smin.i32(i32 %limit, i32 %base)
  %diff = sub i32 %base, %low
  %cap = call i32 @llvm.umin.i32(i32 %diff, i32 999)
  %visits = add nuw nsw i32 %cap, 1
  %enough = icmp sgt i32 %base, %limit
  br i1 %enough, label %ph, label %exit
ph:
  %aligned = and i32 %visits, 2046
  br label %loop
loop:
  %i = phi i32 [0, %ph], [%next, %loop]
  %next = add i32 %i, 2
  %done = icmp eq i32 %next, %aligned
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @ascending_main(i32 noundef %base, i32 noundef %limit) "java-method" {
entry:
  %diff = sub i32 %limit, %base
  %cap = call i32 @llvm.umin.i32(i32 %diff, i32 1000)
  %visits = call i32 @llvm.umax.i32(i32 %cap, i32 1)
  %wide = zext nneg i32 %visits to i64
  %short = icmp ult i32 %diff, 8
  br i1 %short, label %exit, label %ph
ph:
  %aligned = and i64 %wide, 1016
  br label %loop
loop:
  %i = phi i64 [0, %ph], [%next, %loop]
  %next = add i64 %i, 8
  %done = icmp eq i64 %next, %aligned
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @widened_pre(i32 noundef %base, i32 noundef %limit) "java-method" {
entry:
  %cap = call i32 @llvm.uadd.sat.i32(i32 %base, i32 1000)
  %clamp = call i32 @llvm.umin.i32(i32 %cap, i32 %limit)
  %first = add nuw i32 %base, 1
  %stop = call i32 @llvm.umax.i32(i32 %clamp, i32 %first)
  %start = zext i32 %base to i64
  br label %loop
loop:
  %i = phi i64 [%start, %entry], [%next, %loop]
  %next = add nuw nsw i64 %i, 1
  %tr = trunc i64 %next to i32
  %done = icmp eq i32 %stop, %tr
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @clamped_post(i32 noundef %base, i32 noundef %limit) "java-method" {
entry:
  %cap = call i32 @llvm.uadd.sat.i32(i32 %base, i32 1000)
  %clamp = call i32 @llvm.umin.i32(i32 %cap, i32 %limit)
  %first = add i32 %base, 1
  %stop = call i32 @llvm.umax.i32(i32 %clamp, i32 %first)
  %safe = icmp ult i32 %base, %limit
  br i1 %safe, label %loop, label %exit
loop:
  %i = phi i32 [%base, %entry], [%next, %loop]
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %stop
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

!java-method-compilation = !{}
