; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s
; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -passes='safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s --check-prefix=ON

declare hotspotcc void @jeandle.safepoint_poll()
declare void @mutate(ptr) "gc-leaf-function"

; The field may be reloaded after every poll. Any successful strict test
; still leaves room for the next unit increment.
define i32 @up(ptr %field, ptr %values) "java-method" {
; CHECK-LABEL: @up(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: %limit = load atomic i32, ptr %field unordered
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret i32
; ON-LABEL: @up(
; ON: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %array = load atomic ptr, ptr %values unordered, align 8
  %p = getelementptr i32, ptr %array, i32 %i
  %v = load i32, ptr %p
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load atomic i32, ptr %field unordered, align 4
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %v
}

define i32 @down(ptr %field, i32 %start) "java-method" {
; CHECK-LABEL: @down(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret i32
; ON-LABEL: @down(
; ON: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %latch ]
  %limit = load i32, ptr %field
  %done = icmp sge i32 %limit, %i
  br i1 %done, label %exit, label %latch
latch:
  %next = sub i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  br label %loop
exit:
  ret i32 %i
}

; The mandatory first update has no ordering guarantee.
define void @first_wrap(ptr %field, i32 %start) "java-method" {
; CHECK-LABEL: @first_wrap(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load i32, ptr %field
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @inclusive(ptr %field) "java-method" {
; CHECK-LABEL: @inclusive(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load i32, ptr %field
  %more = icmp sle i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @stride(ptr %field) "java-method" {
; CHECK-LABEL: @stride(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, 2
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load i32, ptr %field
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @dynamic_stride(ptr %field, i32 noundef %step) "java-method" {
; CHECK-LABEL: @dynamic_stride(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add nsw i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load i32, ptr %field
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @wrong_direction(ptr %field) "java-method" {
; CHECK-LABEL: @wrong_direction(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, -1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load i32, ptr %field
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @volatile_limit(ptr %field) "java-method" {
; CHECK-LABEL: @volatile_limit(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load volatile i32, ptr %field
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @acquire_limit(ptr %field) "java-method" {
; CHECK-LABEL: @acquire_limit(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load atomic i32, ptr %field acquire, align 4
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @write(ptr %field) "java-method" {
; CHECK-LABEL: @write(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  store i32 %next, ptr %field
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load i32, ptr %field
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @leaf_write(ptr %field) "java-method" {
; CHECK-LABEL: @leaf_write(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add nsw i32 %i, 1
  call void @mutate(ptr %field)
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load i32, ptr %field
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; The inner loop provides the only poll on the unbounded outer backedge.
define void @ancestor(ptr %field) "java-method" {
; CHECK-LABEL: @ancestor(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %outer
outer:
  br label %loop
loop:
  %i = phi i32 [ 0, %outer ], [ %next, %loop ]
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %limit = load i32, ptr %field
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %outer
}

!java-method-compilation = !{}
