; RUN: sed 's/trunc nuw i64 %next/trunc i64 %next/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD4
; BAD4: loop with header 'loop' in function 'single_update' has an uncovered backedge
; RUN: sed 's/add nsw i32 %j, %%step/add i32 %j, %%step/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD3
; BAD3: loop with header 'loop' in function 'signed_pair' has an uncovered backedge
; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/and i64 %visits, -8/and i64 %visits, -4/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD0
; BAD0: loop with header 'loop' in function 'descending_main' has an uncovered backedge
; RUN: sed 's/add nsw i32 %iv, -2/add nsw i32 %iv, 0/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD1
; BAD1: loop with header 'loop' in function 'descending_checked' has an uncovered backedge
; RUN: sed 's/icmp sgt i32 %%step, 0/icmp sge i32 %%step, 0/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD2
; BAD2: loop with header 'loop' in function 'widened_step' has an uncovered backedge

declare i32 @llvm.umin.i32(i32, i32)

define void @descending_main(i32 noundef %base, i32 noundef %limit) "java-method" {
entry:
  %w = zext nneg i32 %base to i64
  %e = add nuw nsw i64 %w, 1
  %low = call i32 @llvm.umin.i32(i32 %limit, i32 %base)
  %lo = zext i32 %low to i64
  %visits = sub nsw i64 %e, %lo
  %diff = sub nsw i64 %w, %lo
  %short = icmp ult i64 %diff, 7
  br i1 %short, label %exit, label %ph
ph:
  %aligned = and i64 %visits, -8
  br label %loop
loop:
  %i = phi i64 [0, %ph], [%next, %loop]
  %next = add i64 %i, 8
  %done = icmp eq i64 %next, %aligned
  br i1 %done, label %exit, label %loop, !llvm.loop !0
exit:
  ret void
}

define void @descending_checked(i32 noundef %base, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) "java-method" {
entry:
  %skip = icmp slt i32 %base, %limit
  br i1 %skip, label %exit, label %test
test:
  %e = add i32 %base, 1
  %visits = sub i32 %e, %limit
  %short = icmp eq i32 %base, %limit
  br i1 %short, label %exit, label %ph
ph:
  %aligned = and i32 %visits, -2
  br label %loop
loop:
  %i = phi i32 [0, %ph], [%next, %body]
  %iv = phi i32 [%base, %ph], [%after, %body]
  %ok = icmp ult i32 %iv, %length
  br i1 %ok, label %body, label %exit
body:
  %after = add nsw i32 %iv, -2
  %next = add i32 %i, 2
  %done = icmp eq i32 %next, %aligned
  br i1 %done, label %exit, label %loop, !llvm.loop !0
exit:
  ret void
}

define void @widened_step(i32 noundef %step, i32 noundef %limit, i32 noundef %len) "java-method" {
entry:
  %positive = icmp sgt i32 %step, 0
  %n = zext nneg i32 %limit to i64
  %p = sext i32 %step to i64
  %last = add nsw i64 %n, -1
  %bound = add nsw i64 %last, %p
  %nowrap = icmp slt i64 %bound, 2147483648
  %guard = and i1 %positive, %nowrap
  %length = zext nneg i32 %len to i64
  %range = icmp ult i64 %last, %length
  %safe = and i1 %guard, %range
  br i1 %safe, label %ph, label %exit
ph:
  %stride = zext nneg i32 %step to i64
  br label %loop
loop:
  %i = phi i64 [0, %ph], [%next, %body]
  %j = add nuw nsw i64 %i, %stride
  %tr = trunc nuw i64 %j to i32
  %more = icmp slt i32 %tr, %limit
  br i1 %more, label %body, label %exit
body:
  %next = add nuw nsw i64 %j, %stride
  %tr2 = trunc nuw i64 %next to i32
  %more2 = icmp slt i32 %tr2, %limit
  br i1 %more2, label %loop, label %exit, !llvm.loop !0
exit:
  ret void
}

define void @signed_pair(i32 noundef %start, i32 noundef %step, i32 noundef %limit) "java-method" {
entry:
  %down = icmp slt i32 %step, 0
  br i1 %down, label %loop, label %exit
loop:
  %i = phi i32 [%start, %entry], [%next, %body]
  %j = add nsw i32 %i, %step
  %done = icmp slt i32 %j, %limit
  br i1 %done, label %exit, label %body
body:
  %next = add nsw i32 %j, %step
  %last = icmp slt i32 %next, %limit
  br i1 %last, label %exit, label %loop, !llvm.loop !0
exit:
  ret void
}

define void @single_update(i32 noundef %start, i32 noundef %step, i32 noundef %limit) "java-method" {
entry:
  %up = icmp sgt i32 %step, 0
  %initial = zext nneg i32 %start to i64
  %stride = zext nneg i32 %step to i64
  br i1 %up, label %loop, label %exit
loop:
  %i = phi i64 [%initial, %entry], [%next, %loop]
  %next = add nuw nsw i64 %i, %stride
  %tr = trunc nuw i64 %next to i32
  %more = icmp sgt i32 %limit, %tr
  br i1 %more, label %loop, label %exit, !llvm.loop !0
exit:
  ret void
}
!java-method-compilation = !{}
!0 = distinct !{!0, !1}
!1 = !{!"jeandle.int.counted", i32 1}
