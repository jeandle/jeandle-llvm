; A profiled short Java square loop is peeled before the first check consumer.
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s

declare void @observe(i1)

define void @peeled_flags(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @peeled_flags(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %lw
  br i1 %enough, label %peel0, label %exit
peel0:
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %exit, label %peel1
peel1:
  %one = icmp eq i32 %n, 1
  br i1 %one, label %exit, label %peel2
peel2:
  %two = icmp eq i32 %n, 2
  br i1 %two, label %exit, label %loop
loop:
  %iv = phi i32 [ 2, %peel2 ], [ %next, %latch ]
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add nuw nsw i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @peeled_plain(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @peeled_plain(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %lw
  br i1 %enough, label %peel0, label %exit
peel0:
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %exit, label %peel1
peel1:
  %one = icmp eq i32 %n, 1
  br i1 %one, label %exit, label %peel2
peel2:
  %two = icmp eq i32 %n, 2
  br i1 %two, label %exit, label %loop
loop:
  %iv = phi i32 [ 2, %peel2 ], [ %next, %latch ]
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @start_equal_limit(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @start_equal_limit(
; CHECK: call void @observe(i1 %ok)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %lw
  br i1 %enough, label %peel0, label %exit
peel0:
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %exit, label %peel1
peel1:
  %one = icmp eq i32 %n, 1
  br i1 %one, label %exit, label %peel2
peel2:
  %two = icmp eq i32 %n, 2
  br i1 false, label %exit, label %loop
loop:
  %iv = phi i32 [ 2, %peel2 ], [ %next, %latch ]
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @start_above_limit(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @start_above_limit(
; CHECK: call void @observe(i1 %ok)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %lw
  br i1 %enough, label %peel0, label %exit
peel0:
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %exit, label %peel1
peel1:
  %one = icmp eq i32 %n, 1
  br i1 %one, label %exit, label %peel2
peel2:
  %two = icmp eq i32 %n, 2
  br i1 %two, label %exit, label %loop
loop:
  %iv = phi i32 [ 4, %peel2 ], [ %next, %latch ]
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @nonunit_wrap(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @nonunit_wrap(
; CHECK: call void @observe(i1 %ok)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %lw
  br i1 %enough, label %peel0, label %exit
peel0:
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %exit, label %peel1
peel1:
  %one = icmp eq i32 %n, 1
  br i1 %one, label %exit, label %peel2
peel2:
  %two = icmp eq i32 %n, 2
  br i1 %two, label %exit, label %loop
loop:
  %iv = phi i32 [ 2, %peel2 ], [ %next, %latch ]
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add i32 %iv, 2
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @signed_update_poison(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @signed_update_poison(
; CHECK: call void @observe(i1 %ok)
entry:
  %domain = icmp ule i32 %n, 4294967295
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %lw
  br i1 %enough, label %peel0, label %exit
peel0:
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %exit, label %peel1
peel1:
  %one = icmp eq i32 %n, 1
  br i1 %one, label %exit, label %peel2
peel2:
  %two = icmp eq i32 %n, 2
  br i1 %two, label %exit, label %loop
loop:
  %iv = phi i32 [ 2147483647, %peel2 ], [ %next, %latch ]
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add nuw nsw i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @unsigned_update_wrap(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @unsigned_update_wrap(
; CHECK: call void @observe(i1 %ok)
entry:
  %domain = icmp ule i32 %n, 4294967295
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %lw
  br i1 %enough, label %peel0, label %exit
peel0:
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %exit, label %peel1
peel1:
  %one = icmp eq i32 %n, 1
  br i1 %one, label %exit, label %peel2
peel2:
  %two = icmp eq i32 %n, 2
  br i1 %two, label %exit, label %loop
loop:
  %iv = phi i32 [ 4294967295, %peel2 ], [ %next, %latch ]
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; A valid unsigned domain does not justify a signed nowrap flag on the update.
; The first increment crosses the sign bit despite Start < Limit.
define void @nonzero_signed_poison(i32 noundef range(i32 -2147483648, -2147483647) %n) {
; CHECK-LABEL: @nonzero_signed_poison(
; CHECK: call void @observe(i1 %ok)
entry:
  br label %loop
loop:
  %iv = phi i32 [ 2147483647, %entry ], [ %next, %loop ]
  %ok = icmp ult i32 %iv, %n
  call void @observe(i1 %ok)
  %next = add nuw nsw i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; With only nuw, the same native unsigned domain is defined.
define void @nonzero_unsigned_domain(i32 noundef range(i32 -2147483648, -2147483647) %n) {
; CHECK-LABEL: @nonzero_unsigned_domain(
; CHECK: call void @observe(i1 true)
entry:
  br label %loop
loop:
  %iv = phi i32 [ 2147483647, %entry ], [ %next, %loop ]
  %ok = icmp ult i32 %iv, %n
  call void @observe(i1 %ok)
  %next = add nuw i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

!java-method-compilation = !{}

; Peeled index 0 and 1 checks canonicalize to these predicates before the
; consumer, even though the cyclic index keeps its unsigned-less predicate.
define void @peeled_constant_checks(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @peeled_constant_checks(
; CHECK: call void @observe(i1 true)
; CHECK: call void @observe(i1 false)
; CHECK: call void @observe(i1 true)
; CHECK: call void @observe(i1 false)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %lw
  br i1 %enough, label %start, label %exit
start:
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %exit, label %peel0
peel0:
  %first = icmp ne i32 %len, 0
  %first_fail = icmp eq i32 0, %len
  call void @observe(i1 %first)
  call void @observe(i1 %first_fail)
  %one = icmp eq i32 %n, 1
  br i1 %one, label %exit, label %peel1
peel1:
  %second = icmp ugt i32 %len, 1
  %second_fail = icmp ule i32 %len, 1
  call void @observe(i1 %second)
  call void @observe(i1 %second_fail)
  br label %exit
exit:
  ret void
}

; No implication is available when the square can be zero or wrap.
define void @unbounded_constant_checks(i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @unbounded_constant_checks(
; CHECK: call void @observe(i1 %first)
; CHECK: call void @observe(i1 %second)
; CHECK: call void @observe(i1 %nonzero_constant)
entry:
  %bound = mul i32 %n, %n
  %enough = icmp ule i32 %bound, %len
  br i1 %enough, label %checks, label %exit
checks:
  %first = icmp ne i32 %len, 0
  %second = icmp ugt i32 %len, 1
  %nonzero_constant = icmp ne i32 %len, 1
  call void @observe(i1 %first)
  call void @observe(i1 %second)
  call void @observe(i1 %nonzero_constant)
  br label %exit
exit:
  ret void
}
