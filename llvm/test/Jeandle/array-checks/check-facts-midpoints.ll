; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s
; Integer sums and differences use their native modular semantics.
declare void @observe(i1)

define void @unsigned_average_32(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @unsigned_average_32(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp ult i32 %lo, %len
  %p1 = icmp ult i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @guarded_average_32(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @guarded_average_32(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp sge i32 %lo, 0
  %p1 = icmp sle i32 %lo, %hi
  %p2 = icmp slt i32 %hi, %len
  %c1 = and i1 %p0, %p1
  %c2 = and i1 %c1, %p2
  br i1 %c2, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @difference_midpoint_32(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @difference_midpoint_32(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp sge i32 %lo, 0
  %p1 = icmp sle i32 %lo, %hi
  %p2 = icmp slt i32 %hi, %len
  %c1 = and i1 %p0, %p1
  %c2 = and i1 %c1, %p2
  br i1 %c2, label %body, label %exit
body:
  %delta = sub i32 %hi, %lo
  %half = lshr i32 %delta, 1
  %idx = add i32 %lo, %half
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @unsigned_average_64(i64 noundef %lo, i64 noundef %hi, i64 noundef %len) {
; CHECK-LABEL: @unsigned_average_64(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp ult i64 %lo, %len
  %p1 = icmp ult i64 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i64 %lo, %hi
  %idx = lshr i64 %sum, 1
  %ok = icmp ult i64 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @guarded_average_64(i64 noundef %lo, i64 noundef %hi, i64 noundef %len) {
; CHECK-LABEL: @guarded_average_64(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp sge i64 %lo, 0
  %p1 = icmp sle i64 %lo, %hi
  %p2 = icmp slt i64 %hi, %len
  %c1 = and i1 %p0, %p1
  %c2 = and i1 %c1, %p2
  br i1 %c2, label %body, label %exit
body:
  %sum = add i64 %lo, %hi
  %idx = lshr i64 %sum, 1
  %ok = icmp ult i64 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @difference_midpoint_64(i64 noundef %lo, i64 noundef %hi, i64 noundef %len) {
; CHECK-LABEL: @difference_midpoint_64(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp sge i64 %lo, 0
  %p1 = icmp sle i64 %lo, %hi
  %p2 = icmp slt i64 %hi, %len
  %c1 = and i1 %p0, %p1
  %c2 = and i1 %c1, %p2
  br i1 %c2, label %body, label %exit
body:
  %delta = sub i64 %hi, %lo
  %half = lshr i64 %delta, 1
  %idx = add i64 %lo, %half
  %ok = icmp ult i64 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @difference_swapped_add(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @difference_swapped_add(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp sge i32 %lo, 0
  %p1 = icmp sle i32 %lo, %hi
  %p2 = icmp slt i32 %hi, %len
  %c1 = and i1 %p0, %p1
  %c2 = and i1 %c1, %p2
  br i1 %c2, label %body, label %exit
body:
  %delta = sub i32 %hi, %lo
  %half = lshr i32 %delta, 1
  %idx = add i32 %half, %lo
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @missing_operand_bound(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @missing_operand_bound(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ult i32 %lo, %len
  br i1 %p0, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @signed_average(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @signed_average(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ult i32 %lo, %len
  %p1 = icmp ult i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = ashr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @zero_shift(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @zero_shift(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ult i32 %lo, %len
  %p1 = icmp ult i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr i32 %sum, 0
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @unknown_shift(i32 noundef %lo, i32 noundef %hi, i32 noundef %len, i32 noundef %shift) {
; CHECK-LABEL: @unknown_shift(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ult i32 %lo, %len
  %p1 = icmp ult i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr i32 %sum, %shift
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @difference_unordered(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @difference_unordered(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ult i32 %lo, %len
  %p1 = icmp ult i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %delta = sub i32 %hi, %lo
  %half = lshr i32 %delta, 1
  %idx = add i32 %lo, %half
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @difference_wrong_base(i32 noundef %lo, i32 noundef %hi, i32 noundef %len, i32 noundef %other) {
; CHECK-LABEL: @difference_wrong_base(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp sge i32 %lo, 0
  %p1 = icmp sle i32 %lo, %hi
  %p2 = icmp slt i32 %hi, %len
  %c1 = and i1 %p0, %p1
  %c2 = and i1 %c1, %p2
  br i1 %c2, label %body, label %exit
body:
  %delta = sub i32 %hi, %other
  %half = lshr i32 %delta, 1
  %idx = add i32 %lo, %half
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @poison_unsigned_sum(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @poison_unsigned_sum(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ult i32 %lo, %len
  %p1 = icmp ult i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add nuw i32 %lo, %hi
  %idx = lshr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @poison_exact_shift(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @poison_exact_shift(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ult i32 %lo, %len
  %p1 = icmp ult i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr exact i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @undefined_operand(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @undefined_operand(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ult i32 %lo, %len
  br i1 %p0, label %body, label %exit
body:
  %sum = add i32 %lo, undef
  %idx = lshr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

; Sign extension after narrow midpoint arithmetic does not preserve unsigned order.
define void @signed_narrow_difference(i8 noundef %lo, i8 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @signed_narrow_difference(
; CHECK: call void @observe(i1 %ok)
entry:
  %ordered = icmp ule i8 %lo, %hi
  %hi_wide = zext i8 %hi to i32
  %bounded = icmp ult i32 %hi_wide, %len
  %safe = and i1 %ordered, %bounded
  br i1 %safe, label %body, label %exit
body:
  %delta = sub i8 %hi, %lo
  %half = lshr i8 %delta, 1
  %middle = add i8 %lo, %half
  %idx = sext i8 %middle to i32
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @transitive_nonnegative(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @transitive_nonnegative(
; CHECK: call void @observe(i1 true)
entry:
  %ground = icmp sge i32 %lo, 0
  %order = icmp sle i32 %lo, %hi
  %bound = icmp slt i32 %hi, %len
  %both = and i1 %ground, %order
  %all = and i1 %both, %bound
  br i1 %all, label %body, label %exit
body:
  %ok = icmp ult i32 %hi, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @signed_cycle_without_ground(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @signed_cycle_without_ground(
; CHECK: call void @observe(i1 %ok)
entry:
  %order = icmp sle i32 %lo, %hi
  %reverse = icmp sle i32 %hi, %lo
  %bound = icmp slt i32 %hi, %len
  %both = and i1 %order, %reverse
  %all = and i1 %both, %bound
  br i1 %all, label %body, label %exit
body:
  %ok = icmp ult i32 %hi, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

; Unrelated signed cycles must not consume the budget for a grounded range proof.
define void @unrelated_signed_cycles(i32 noundef %x, i32 noundef %y, i32 noundef %z,
                                     i32 noundef %hash, i32 noundef %mask, i32 noundef %len) {
; CHECK-LABEL: @unrelated_signed_cycles(
; CHECK: call void @observe(i1 true)
entry:
  %xy = icmp sle i32 %x, %y
  %yx = icmp sle i32 %y, %x
  %xz = icmp sle i32 %x, %z
  %zx = icmp sle i32 %z, %x
  %bound = icmp ult i32 %mask, %len
  %a = and i1 %xy, %yx
  %b = and i1 %xz, %zx
  %c = and i1 %a, %b
  %all = and i1 %c, %bound
  br i1 %all, label %body, label %exit
body:
  %idx = and i32 %hash, %mask
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

!java-method-compilation = !{!0}
!0 = !{}

; The overflow-safe unsigned average rounds toward the smaller endpoint.
define void @bitwise_average(i32 noundef %x, i32 noundef %y, i32 noundef %len) {
; CHECK-LABEL: @bitwise_average(
; CHECK: call void @observe(i1 true)
entry:
  %a = icmp ult i32 %x, %len
  %b = icmp ult i32 %y, %len
  %both = and i1 %a, %b
  br i1 %both, label %body, label %exit
body:
  %same = and i32 %x, %y
  %diff = xor i32 %y, %x
  %half = lshr i32 %diff, 1
  %mean = add nuw i32 %half, %same
  %ok = icmp ult i32 %mean, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @mismatched_bitwise_operands(i32 noundef %x, i32 noundef %y, i32 noundef %z, i32 noundef %len) {
; CHECK-LABEL: @mismatched_bitwise_operands(
; CHECK: call void @observe(i1 %ok)
entry:
  %a = icmp ult i32 %x, %len
  %b = icmp ult i32 %y, %len
  %both = and i1 %a, %b
  br i1 %both, label %body, label %exit
body:
  %same = and i32 %x, %y
  %diff = xor i32 %x, %z
  %half = lshr i32 %diff, 1
  %index = add i32 %half, %same
  %ok = icmp ult i32 %index, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @exclusive_high(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @exclusive_high(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp ult i32 %lo, %len
  %p1 = icmp ule i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @exclusive_low(i64 noundef %lo, i64 noundef %hi, i64 noundef %len) {
; CHECK-LABEL: @exclusive_low(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp ule i64 %lo, %len
  %p1 = icmp ult i64 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i64 %lo, %hi
  %idx = lshr i64 %sum, 1
  %ok = icmp ult i64 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @both_inclusive(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @both_inclusive(
; CHECK: call void @observe(i1 %ok)
entry:
  %p0 = icmp ule i32 %lo, %len
  %p1 = icmp ule i32 %hi, %len
  %c1 = and i1 %p0, %p1
  br i1 %c1, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @bitwise_exclusive(i32 noundef %x, i32 noundef %y, i32 noundef %len) {
; CHECK-LABEL: @bitwise_exclusive(
; CHECK: call void @observe(i1 true)
entry:
  %a = icmp ule i32 %x, %len
  %b = icmp ult i32 %y, %len
  %both = and i1 %a, %b
  br i1 %both, label %body, label %exit
body:
  %same = and i32 %x, %y
  %diff = xor i32 %y, %x
  %half = lshr i32 %diff, 1
  %mean = add nuw i32 %half, %same
  %ok = icmp ult i32 %mean, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @difference_exclusive(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @difference_exclusive(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp sge i32 %lo, 0
  %p1 = icmp slt i32 %lo, %hi
  %p2 = icmp sle i32 %hi, %len
  %c1 = and i1 %p0, %p1
  %c2 = and i1 %c1, %p2
  br i1 %c2, label %body, label %exit
body:
  %delta = sub i32 %hi, %lo
  %half = lshr i32 %delta, 1
  %idx = add i32 %lo, %half
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @ordered_exclusive(i32 noundef %lo, i32 noundef %hi, i32 noundef %len) {
; CHECK-LABEL: @ordered_exclusive(
; CHECK: call void @observe(i1 true)
entry:
  %p0 = icmp sge i32 %lo, 0
  %p1 = icmp slt i32 %lo, %hi
  %p2 = icmp sle i32 %hi, %len
  %c1 = and i1 %p0, %p1
  %c2 = and i1 %c1, %p2
  br i1 %c2, label %body, label %exit
body:
  %sum = add i32 %lo, %hi
  %idx = lshr i32 %sum, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}
