; Both sides establish their own relation. Only the selected pair reaches the
; last test. Calls are observable so the join survives ordinary CFG cleanup.
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s

declare void @visit(i32)
declare void @visit_left(i32)
declare void @visit_right(i32)
declare void @use_both(i32, i32)
declare void @observe(i1)

define i1 @checked_pair(i1 noundef %which, i32 noundef %i, i32 noundef %j,
                        i32 noundef %lenA, i32 noundef %lenB) {
; CHECK-LABEL: @checked_pair(
; CHECK: call void @use_both
; CHECK-NEXT: call void @observe(i1 true)
entry:
  br i1 %which, label %left, label %right
left:
  %okA = icmp ult i32 %i, %lenA
  br i1 %okA, label %left.ok, label %failedA
left.ok:
  call void @visit_left(i32 1)
  br label %join
right:
  %okB = icmp ult i32 %j, %lenB
  br i1 %okB, label %right.ok, label %failedB
right.ok:
  call void @visit_right(i32 2)
  br label %join
join:
  %idx = phi i32 [ %i, %left.ok ], [ %j, %right.ok ]
  %len = phi i32 [ %lenA, %left.ok ], [ %lenB, %right.ok ]
  call void @use_both(i32 %idx, i32 %len)
  %again = icmp ult i32 %idx, %len
  call void @observe(i1 %again)
  ret i1 %again
failedA:
  call void @visit(i32 -1)
  ret i1 false
failedB:
  call void @visit(i32 -2)
  ret i1 false
}

; A different pairing on one edge must retain its range check.
define i1 @mismatched(i1 noundef %first, i32 noundef %i, i32 noundef %j,
                      i32 noundef %a, i32 noundef %b) {
; CHECK-LABEL: @mismatched(
; CHECK: %ok = icmp ult
entry:
  br i1 %first, label %left, label %right
left:
  %l = icmp ult i32 %i, %a
  br i1 %l, label %merge, label %fail
right:
  %r = icmp ult i32 %j, %b
  br i1 %r, label %merge, label %fail
merge:
  %idx = phi i32 [ %i, %left ], [ %j, %right ]
  %len = phi i32 [ %a, %left ], [ %a, %right ]
  %ok = icmp ult i32 %idx, %len
  ret i1 %ok
fail:
  ret i1 false
}

define i1 @floor_mod(i32 noundef %x, i32 noundef range(i32 1, -2147483648) %d) {
; CHECK-LABEL: @floor_mod(
; CHECK: ret i1 true
  %r = srem i32 %x, %d
  %neg = icmp slt i32 %r, 0
  %adj = add i32 %r, %d
  %idx = select i1 %neg, i32 %adj, i32 %r
  %ok = icmp ult i32 %idx, %d
  ret i1 %ok
}

define i1 @inlined_floor_mod(i64 noundef %x, i64 noundef range(i64 1, -9223372036854775808) %d) {
; CHECK-LABEL: @inlined_floor_mod(
; CHECK: ret i1 true
  %r = srem i64 %x, %d
  %pos = icmp sgt i64 %x, -1
  %zero = icmp eq i64 %r, 0
  %noadd = or i1 %pos, %zero
  %adjust = select i1 %noadd, i64 0, i64 %d
  %idx = add i64 %r, %adjust
  %ok = icmp ult i64 %idx, %d
  ret i1 %ok
}

; Negative multiples have a zero remainder and must not be adjusted.
define i1 @adjust_zero_remainder(i32 noundef %x, i32 noundef range(i32 1, -2147483648) %d) {
; CHECK-LABEL: @adjust_zero_remainder(
; CHECK: ret i1 %ok
  %r = srem i32 %x, %d
  %neg = icmp slt i32 %x, 0
  %bias = select i1 %neg, i32 %d, i32 0
  %idx = add i32 %r, %bias
  %ok = icmp ult i32 %idx, %d
  ret i1 %ok
}
!java-method-compilation = !{!0}
!0 = !{}

; A different modulus for the addition can produce index == d.
define i1 @wrong_divisor(i32 noundef %x, i32 noundef range(i32 1, -2147483648) %d,
                         i32 noundef %other) {
; CHECK-LABEL: @wrong_divisor(
; CHECK: ret i1 %ok
  %r = srem i32 %x, %d
  %neg = icmp slt i32 %r, 0
  %adj = add i32 %r, %other
  %idx = select i1 %neg, i32 %adj, i32 %r
  %ok = icmp ult i32 %idx, %d
  ret i1 %ok
}

define i1 @unchecked_side(i1 noundef %first, i32 noundef %i, i32 noundef %j,
                          i32 noundef %a, i32 noundef %b) {
; CHECK-LABEL: @unchecked_side(
; CHECK: %ok = icmp ult
  br i1 %first, label %left, label %right
left:
  %l = icmp ult i32 %i, %a
  br i1 %l, label %merge, label %fail
right:
  call void @visit_right(i32 %j)
  br label %merge
merge:
  %idx = phi i32 [ %i, %left ], [ %j, %right ]
  %len = phi i32 [ %a, %left ], [ %b, %right ]
  %ok = icmp ult i32 %idx, %len
  ret i1 %ok
fail:
  ret i1 false
}

; Stripping a value-preserving zext can expose two different PHI widths.
define i1 @mixed_width(i1 noundef %first, i32 noundef %i, i32 noundef %j,
                       i64 noundef %a, i64 noundef %b) {
; CHECK-LABEL: @mixed_width(
; CHECK: ret i1 %ok
  br i1 %first, label %left, label %right
left:
  call void @visit_left(i32 %i)
  br label %merge
right:
  call void @visit_right(i32 %j)
  br label %merge
merge:
  %idx = phi i32 [ %i, %left ], [ %j, %right ]
  %len = phi i64 [ %a, %left ], [ %b, %right ]
  %wide = zext i32 %idx to i64
  %ok = icmp ult i64 %wide, %len
  ret i1 %ok
}
