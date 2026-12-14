; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn %s 2>&1 | FileCheck %s
;
; CHECK-NOT: in function 'widened_aligned'
; CHECK-NOT: in function 'fixed_five'
; CHECK-NOT: in function 'exit_before_latch'
; CHECK-NOT: in function 'full_int_distance'
; CHECK:     in function 'forged_modular'
; CHECK:     in function 'native_long'
; CHECK-NOT: in function 'widened_aligned'

; A rewritten equality needs an ordered, step-aligned target inside the int
; domain. A tag alone proves neither progress nor reachability.
define void @widened_aligned(i32 noundef %n, ptr %out) "java-method" {
entry:
  %large = icmp sge i32 %n, 8
  br i1 %large, label %ph, label %exit
ph:
  %count = and i32 %n, -8
  %limit = sext i32 %count to i64
  br label %loop
loop:
  %i = phi i64 [ 0, %ph ], [ %next, %loop ]
  store volatile i64 %i, ptr %out
  %next = add nuw nsw i64 %i, 8
  %more = icmp ne i64 %next, %limit
  br i1 %more, label %loop, label %exit, !llvm.loop !0
exit: ret void
}

define void @fixed_five(ptr %out) "java-method" {
entry: br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  store volatile i32 %i, ptr %out
  %next = add nsw i32 %i, 5
  %more = icmp ne i32 %next, 500
  br i1 %more, label %loop, label %exit, !llvm.loop !0
exit: ret void
}

; Unrolling can put the loop annotation on the original exiting branch,
; with a different block performing the last few iterations and backedge.
define void @exit_before_latch(ptr %out) "java-method" {
entry: br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  store volatile i32 %i, ptr %out
  %done = icmp eq i32 %i, 96
  br i1 %done, label %exit, label %latch, !llvm.loop !0
latch:
  %next = add nuw nsw i32 %i, 8
  br label %loop
exit: ret void
}

; Unrolling can count int iterations in an unsigned counter. With a negative
; start and positive end, their distance can exceed signed INT_MAX.
define void @full_int_distance(i32 noundef %start, i32 noundef %n, ptr %out) "java-method" {
entry:
  %entered = icmp slt i32 %start, %n
  br i1 %entered, label %size, label %exit
size:
  %delta = sub i32 %start, %n
  %short = icmp ugt i32 %delta, -8
  br i1 %short, label %exit, label %ph
ph:
  %distance = sub i32 %n, %start
  %limit = and i32 %distance, -8
  br label %loop
loop:
  %i = phi i32 [ 0, %ph ], [ %next, %loop ]
  store volatile i32 %i, ptr %out
  %next = add i32 %i, 8
  %more = icmp ne i32 %next, %limit
  br i1 %more, label %loop, label %exit, !llvm.loop !0
exit: ret void
}

define void @forged_modular(i32 noundef %n, ptr %out) "java-method" {
entry:
  %large = icmp sge i32 %n, 8
  %limit = sext i32 %n to i64
  br i1 %large, label %loop, label %exit
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  store volatile i64 %i, ptr %out
  %next = add i64 %i, 8
  %more = icmp ne i64 %next, %limit
  br i1 %more, label %loop, label %exit, !llvm.loop !0
exit: ret void
}

define void @native_long(i32 noundef %n, ptr %out) "java-method" {
entry:
  %large = icmp sge i32 %n, 1
  %limit = sext i32 %n to i64
  br i1 %large, label %loop, label %exit
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  store volatile i64 %i, ptr %out
  %next = add nuw nsw i64 %i, 1
  %more = icmp ne i64 %next, %limit
  br i1 %more, label %loop, label %exit
exit: ret void
}

!0 = distinct !{!0, !1}
!1 = !{!"jeandle.int.counted", i32 1}
!java-method-compilation = !{}

; Unrolled by two with a separate exit for every lane. The length can
; be odd. Removing the first exit would make those targets unreachable.
; CHECK-NOT: in function 'both_lanes'
; CHECK: in function 'skips_odd'
define void @both_lanes(i32 noundef range(i32 1, 1000) %length, ptr %out) "java-method" {
entry:
  %end = zext nneg i32 %length to i64
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %latch ]
  store volatile i64 %i, ptr %out
  %odd = or disjoint i64 %i, 1
  %first = icmp eq i64 %odd, %end
  br i1 %first, label %exit, label %latch
latch:
  %next = add nuw nsw i64 %i, 2
  %done = icmp eq i64 %next, %end
  br i1 %done, label %exit, label %loop, !llvm.loop !0
exit: ret void
}

define void @skips_odd(i32 noundef range(i32 1, 1000) %length, ptr %out) "java-method" {
entry:
  %end = zext nneg i32 %length to i64
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  store volatile i64 %i, ptr %out
  %next = add nuw nsw i64 %i, 2
  %done = icmp eq i64 %next, %end
  br i1 %done, label %exit, label %loop, !llvm.loop !0
exit: ret void
}
