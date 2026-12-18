; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S %s | FileCheck %s
; RUN: sed 's/, !prof !0$//' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck --check-prefix=UNPROFILED %s
; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each %s -o %t
; RUN: lli %t
; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -jeandle-affine-min-trip-count=0 -S %s | FileCheck --check-prefix=MIN %s
; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -jeandle-affine-min-trip-count=1 -S %s | FileCheck --check-prefix=MIN %s
; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -jeandle-affine-min-trip-count=4294967295 -verify-each %s -o %t
; RUN: lli %t
; REQUIRES: native

; The second check can fail after the sum has already changed. Negative, zero,
; and wrapping steps must reach the original checked accesses.
define i32 @scan(i32 noundef %scale, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) {
; An unknown trip count cannot amortize a variable-denominator division in
; the entry. A profitable full-loop version may still avoid the checks.
; UNPROFILED-LABEL: define i32 @scan(
; UNPROFILED-NOT: udiv i32
; UNPROFILED-NOT: loop.postloop:
; UNPROFILED-LABEL: define i32 @rotated(
; CHECK-LABEL: define i32 @scan(
; CHECK: udiv i32
; CHECK: loop:
; CHECK: br i1 true,
; CHECK: second:
; CHECK: br i1 true,
; CHECK: loop.postloop:
; CHECK: icmp ult i32
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %sum = phi i32 [ 0, %preheader ], [ %sum2, %body ]
  %x = mul i32 %i, %scale
  %ok = icmp ult i32 %x, %length
  br i1 %ok, label %second, label %fail
second:
  %sum1 = add i32 %sum, 11
  %y = add i32 %x, 2
  %ok2 = icmp ult i32 %y, %length
  br i1 %ok2, label %body, label %fail
body:
  %sum2 = add i32 %sum1, 1
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %limit
  br i1 %again, label %loop, label %exit, !prof !0
fail:
  %partial = phi i32 [ %sum, %loop ], [ %sum1, %second ]
  ret i32 %partial
exit:
  ret i32 %sum2
empty:
  ret i32 0
}

define i32 @rotated(i32 noundef %limit, i32 noundef %scale, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @rotated(
; CHECK-NOT: postloop
; CHECK: ret i32
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %index = mul i32 %i, %scale
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

define i32 @batch(i32 noundef %start, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @batch(
; CHECK: affine.fast
; CHECK: %ok.affine.slow = icmp ult
; CHECK: loop:
; CHECK: br i1 true
entry:
  br label %loop
loop:
  %tick = phi i64 [ 0, %entry ], [ %next, %body ]
  %idx = phi i32 [ %start, %entry ], [ %idx.next, %body ]
  %ok = icmp ult i32 %idx, %length
  br i1 %ok, label %body, label %fail
body:
  %idx.next = add i32 %idx, 1
  %next = add nuw nsw i64 %tick, 1
  %more = icmp ule i64 %tick, 998
  br i1 %more, label %loop, label %exit
fail:
  ret i32 %idx
exit:
  ret i32 -1
}

; The trip count is two, but the physical induction variable advances by two.
define i32 @old_tick_nonunit(i32 noundef range(i32 0, -2147483648) %length) {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 2
  %more = icmp slt i32 %i, 2
  br i1 %more, label %loop, label %exit
fail:
  ret i32 %i
exit:
  ret i32 -1
}

define i32 @fixed(i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @fixed(
; CHECK: loop.postloop:
; CHECK: br i1 false
; MIN-LABEL: define i32 @fixed(
; MIN: loop.postloop:
; MIN: br i1 false
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
empty:
  ret i32 -1
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %scaled = mul i32 %i, 3
  %index = add i32 %scaled, 2
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
fail:
  ret i32 %i
exit:
  ret i32 %next
}

define i32 @fixed_group(i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @fixed_group(
; CHECK: icmp ugt i32 %length, 29
; MIN-LABEL: define i32 @fixed_group(
; MIN: icmp ugt i32 %length, 2
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
empty:
  ret i32 -1
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %scaled = mul i32 %i, 3
  %before = icmp ult i32 %scaled, %length
  br i1 %before, label %second, label %fail
second:
  %index = add i32 %scaled, 2
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
fail:
  ret i32 %i
exit:
  ret i32 %next
}

@last_seen = global i32 -1

define i32 @wrapping_step(i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) {
; Only two successful iterations are possible at this stride. The default
; prefix threshold skips division and dispatch for such a short prefix.
; CHECK-LABEL: define i32 @wrapping_step(
; CHECK-NOT: loop.postloop:
; CHECK: ret i32
; MIN-LABEL: define i32 @wrapping_step(
; MIN: loop.postloop:
; MIN: br i1 false
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
empty:
  ret i32 -1
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %scaled = mul i32 %i, 1073741824
  %index = add i32 %scaled, 0
  store volatile i32 %i, ptr @last_seen, align 4
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
fail:
  ret i32 %i
exit:
  ret i32 %next
}

define i32 @signed_step(i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @signed_step(
; CHECK: icmp slt i32
; MIN-LABEL: define i32 @signed_step(
; MIN: icmp slt i32
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
empty:
  ret i32 -1
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %scaled = mul i32 %i, 1073741824
  %index = add i32 %scaled, 0
  %ok = icmp slt i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
fail:
  ret i32 %i
exit:
  ret i32 %next
}

define i32 @max_offset_step(i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @max_offset_step(
; CHECK: ret i32
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
empty:
  ret i32 -1
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %scaled = mul i32 %i, 2147483647
  %index = add i32 %scaled, 2147483647
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
fail:
  ret i32 %i
exit:
  ret i32 %next
}

define i32 @main() {
  %a = call i32 @scan(i32 3, i32 4103, i32 12290)
  %b = call i32 @scan(i32 -1, i32 10, i32 12)
  %c = call i32 @scan(i32 0, i32 10, i32 3)
  %d = call i32 @scan(i32 2147483647, i32 3, i32 1)
  %e = call i32 @scan(i32 3, i32 0, i32 0)
  %f = call i32 @scan(i32 3, i32 2, i32 999)
  %ok1 = icmp eq i32 %a, 49163
  %ok2 = icmp eq i32 %b, 12
  %ok3 = icmp eq i32 %c, 120
  %ok4 = icmp eq i32 %d, 11
  %ok5 = icmp eq i32 %e, 0
  %ok6 = icmp eq i32 %f, 24
  %f1 = and i1 %ok1, %ok2
  %f2 = and i1 %ok3, %ok4
  %f3 = and i1 %ok5, %ok6
  %f4 = and i1 %f1, %f2
  %all = and i1 %f3, %f4
  %g = call i32 @batch(i32 1, i32 1000)
  %ok7 = icmp eq i32 %g, 1000
  %h = call i32 @batch(i32 1, i32 1001)
  %ok8 = icmp eq i32 %h, -1
  %f5 = and i1 %ok7, %ok8
  %result = and i1 %all, %f5
  %j = call i32 @rotated(i32 -1, i32 3, i32 1)
  %k = call i32 @rotated(i32 0, i32 3, i32 0)
  %ok9 = icmp eq i32 %j, 1
  %ok10 = icmp eq i32 %k, -1
  %f6 = and i1 %ok9, %ok10
  %result2 = and i1 %result, %f6
  %last = call i32 @old_tick_nonunit(i32 1)
  %ok11 = icmp eq i32 %last, 2
  %result3 = and i1 %result2, %ok11
  %nine = call i32 @fixed(i32 32, i32 29)
  %ten = call i32 @fixed(i32 32, i32 30)
  %max = call i32 @max_offset_step(i32 2, i32 2147483647)
  %ok12 = icmp eq i32 %nine, 9
  %ok13 = icmp eq i32 %ten, 10
  %ok14 = icmp eq i32 %max, 0
  %f7 = and i1 %ok12, %ok13
  %f8 = and i1 %f7, %ok14
  %result4 = and i1 %result3, %f8
  %unsigned_fail = call i32 @wrapping_step(i32 4, i32 2147483647)
  %observed = load volatile i32, ptr @last_seen, align 4
  %signed_ok = call i32 @signed_step(i32 4, i32 2147483647)
  %group9 = call i32 @fixed_group(i32 32, i32 29)
  %group10 = call i32 @fixed_group(i32 32, i32 30)
  %ok15 = icmp eq i32 %unsigned_fail, 2
  %ok16 = icmp eq i32 %signed_ok, 4
  %ok17 = icmp eq i32 %group9, 9
  %ok18 = icmp eq i32 %group10, 10
  %f9 = and i1 %ok15, %ok16
  %f10 = and i1 %ok17, %ok18
  %f11 = and i1 %f9, %f10
  %result5 = and i1 %result4, %f11
  %side_effect = icmp eq i32 %observed, 2
  %result6 = and i1 %side_effect, %result5
  %code = select i1 %result6, i32 0, i32 1
  ret i32 %code
}

!java-method-compilation = !{}

!0 = !{!"branch_weights", i32 127, i32 1}
