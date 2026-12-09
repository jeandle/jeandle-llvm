; RUN: opt -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' \
; RUN:   -jeandle-verify-safepoint-coverage=fatal -jeandle-loop-strip-mining-iter=0 -S < %s | FileCheck %s

; With batching disabled, a signed int counted loop can run to its limit.

declare hotspotcc void @jeandle.safepoint_poll()

define void @unbounded_counted(i32 %n) "java-method" {
entry:
  br label %loop.header

loop.header:
  %iv = phi i32 [ 0, %entry ], [ %iv.next, %loop.header ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %iv) ]
  %iv.next = add nsw i32 %iv, 1
  %exit.cond = icmp slt i32 %iv.next, %n
  br i1 %exit.cond, label %loop.header, label %exit

exit:
  ret void
}

; Pre-test (while-form) loop with a runtime bound and no nuw/nsw on the IV
; increment, as the Java frontend emits it: the exit test compares the
; current IV and the latch increments only on the continuing path.
define void @pretest_counted(i32 %n) "java-method" {
entry:
  br label %loop.header

loop.header:
  %iv = phi i32 [ 0, %entry ], [ %iv.next, %loop.latch ]
  %exit.cond = icmp slt i32 %iv, %n
  br i1 %exit.cond, label %loop.latch, label %exit

loop.latch:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %iv) ]
  %iv.next = add i32 %iv, 1
  br label %loop.header

exit:
  ret void
}

define void @bounded_counted(ptr %a) "java-method" {
entry:
  br label %loop.header

loop.header:
  %iv = phi i32 [ 0, %entry ], [ %iv.next, %loop.header ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %iv) ]
  %p = getelementptr inbounds i32, ptr %a, i32 %iv
  store i32 0, ptr %p
  %iv.next = add nuw nsw i32 %iv, 1
  %exit.cond = icmp slt i32 %iv.next, 1000
  br i1 %exit.cond, label %loop.header, label %exit

exit:
  ret void
}

!java-method-compilation = !{}

; CHECK-LABEL: @unbounded_counted(
; CHECK-NOT:   call hotspotcc void @jeandle.safepoint_poll
; CHECK: br i1 %exit.cond, label %loop.header, label %exit, !llvm.loop ![[ID:[0-9]+]]
; CHECK-LABEL: @pretest_counted(
; CHECK-NOT:   call hotspotcc void @jeandle.safepoint_poll
; CHECK-LABEL: @bounded_counted(
; CHECK-NOT:   call hotspotcc void @jeandle.safepoint_poll

; A widened address induction can still have an int-controlled exit.
define void @widened_java_int(i32 noundef %n) "java-method" {
entry:
  %entered = icmp sgt i32 %n, 0
  br i1 %entered, label %loop, label %exit
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %next = add nuw nsw i64 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %checked = trunc i64 %next to i32
  %done = icmp eq i32 %checked, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}
; CHECK-LABEL: @widened_java_int(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; An unguarded equality might require crossing INT_MAX to reach its target.
define void @modular_equality(i32 noundef %start, i32 noundef %limit) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp eq i32 %next, %limit
  br i1 %done, label %exit, label %loop
exit:
  ret void
}
; CHECK-LABEL: @modular_equality(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; At INT_MAX a post-tested update can wrap before the first test.
define void @first_update_can_wrap(i32 noundef %start, i32 %limit) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %again = icmp slt i32 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
; CHECK-LABEL: @first_update_can_wrap(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; No integral constant stride can be inferred from this runtime value.
define void @dynamic_stride(i32 %step) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add nsw i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %again = icmp slt i32 %next, 10000
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
; CHECK-LABEL: @dynamic_stride(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; Widening the Java bound in a real long loop does not change the controller.
define void @native_long_with_int_bound(i32 noundef %n) "java-method" {
entry:
  %entered = icmp sgt i32 %n, 0
  %limit = zext i32 %n to i64
  br i1 %entered, label %loop, label %exit
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %next = add nuw nsw i64 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %done = icmp eq i64 %next, %limit
  br i1 %done, label %exit, label %loop
exit:
  ret void
}
; CHECK-LABEL: @native_long_with_int_bound(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; The guarded limit leaves room for the potential two-step overshoot.
define void @guarded_stride_two(i32 noundef %n) "java-method" {
entry:
  %safe = icmp sle i32 %n, 2147483646
  br i1 %safe, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, 2
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
; CHECK-LABEL: @guarded_stride_two(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; An inclusive descending test at INT_MIN would wrap to INT_MAX.
define void @descending_inclusive(i32 noundef %n) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = sub i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %again = icmp sge i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
; CHECK-LABEL: @descending_inclusive(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; The guards on the fast path establish both entry and the inclusive margin.
define void @guarded_descending_inclusive(i32 noundef %start, i32 noundef %n) "java-method" {
entry:
  %safe = icmp ne i32 %n, -2147483648
  %ordered = icmp sge i32 %start, %n
  %enter = and i1 %safe, %ordered
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = sub i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %again = icmp sge i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
; CHECK-LABEL: @guarded_descending_inclusive(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; A byte update represented as i32 arithmetic plus sign extension can reach
; 100 before truncation changes the result. A bound of 128 can never be met.
define void @byte_feedback(i32 noundef range(i32 1, 101) %n) "java-method" {
entry: br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = add i32 %i, 1
  %byte = trunc i32 %sum to i8
  %next = sext i8 %byte to i32
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit
exit: ret void
}
; CHECK-LABEL: @byte_feedback(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

define void @wrapping_byte_feedback() "java-method" {
entry: br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = add nsw i32 %i, 1
  %byte = trunc i32 %sum to i8
  %next = sext i8 %byte to i32
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %again = icmp slt i32 %next, 128
  br i1 %again, label %loop, label %exit
exit: ret void
}
; CHECK-LABEL: @wrapping_byte_feedback(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

define void @native_short(i16 noundef %n) "java-method" {
entry: br label %loop
loop:
  %i = phi i16 [ 0, %entry ], [ %next, %loop ]
  %next = add i16 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i16 %next) ]
  %again = icmp slt i16 %next, %n
  br i1 %again, label %loop, label %exit
exit: ret void
}
; CHECK-LABEL: @native_short(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

declare i16 @llvm.sadd.sat.i16(i16, i16)

; A saturating short recurrence can stay at SHRT_MAX indefinitely.
define void @saturated_short(i16 noundef %n) "java-method" {
entry: br label %loop
loop:
  %i = phi i16 [ 0, %entry ], [ %next, %loop ]
  %next = call i16 @llvm.sadd.sat.i16(i16 %i, i16 1)
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i16 %next) ]
  %again = icmp sle i16 %next, %n
  br i1 %again, label %loop, label %exit
exit: ret void
}
; CHECK-LABEL: @saturated_short(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void

; CHECK: ![[ID]] = distinct !{![[ID]], ![[ORIGIN:[0-9]+]]}
; CHECK: ![[ORIGIN]] = !{!"jeandle.int.counted", i32 1}
