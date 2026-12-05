; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s
; RUN: sed '/^!java-method-compilation/d' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=NOJAVA
; NOJAVA-LABEL: @square(
; NOJAVA: call void @observe(i1 %ok)
; Native-width operations intentionally carry no nsw/nuw flags.
declare void @observe(i1)

define void @square(i32 noundef %i, i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @square(
; CHECK: call void @observe(i1 true)
entry:
  %nr = icmp ult i32 %n, 46341
  %ir = icmp ult i32 %i, %n
  %r = and i1 %nr, %ir
  br i1 %r, label %size, label %exit
size:
  %bound = mul i32 %n, %n
  %enough = icmp ule i32 %bound, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = mul i32 %i, %i
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @square_long(i64 noundef %i, i64 noundef %n, i64 noundef %len) {
; CHECK-LABEL: @square_long(
; CHECK: call void @observe(i1 true)
entry:
  %nr = icmp ult i64 %n, 46341
  %ir = icmp ult i64 %i, %n
  %r = and i1 %nr, %ir
  br i1 %r, label %size, label %exit
size:
  %bound = mul i64 %n, %n
  %enough = icmp ule i64 %bound, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = mul i64 %i, %i
  %ok = icmp ult i64 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @square_wrap(i32 noundef %i, i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @square_wrap(
; CHECK: call void @observe(i1 %ok)
entry:
  %nr = icmp ult i32 %n, 65537
  %ir = icmp ult i32 %i, %n
  %r = and i1 %nr, %ir
  br i1 %r, label %size, label %exit
size:
  %bound = mul i32 %n, %n
  %enough = icmp ule i32 %bound, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = mul i32 %i, %i
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @related_add(i32 noundef %i, i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @related_add(
; CHECK: call void @observe(i1 true)
entry:
  %nr = icmp ult i32 %n, 10001
  %ir = icmp ult i32 %i, %n
  %r = and i1 %nr, %ir
  br i1 %r, label %size, label %exit
size:
  %bound = add i32 %n, %n
  %enough = icmp ule i32 %bound, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = add i32 %i, %i
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @related_wrap(i32 noundef %i, i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @related_wrap(
; CHECK: call void @observe(i1 %ok)
entry:
  %nr = icmp ult i32 %n, -1
  %ir = icmp ult i32 %i, %n
  %r = and i1 %nr, %ir
  br i1 %r, label %size, label %exit
size:
  %bound = add i32 %n, %n
  %enough = icmp ule i32 %bound, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = add i32 %i, %i
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @mask(i32 noundef %i, i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @mask(
; CHECK: call void @observe(i1 true)
entry:
  %positive = icmp sgt i32 %n, 0
  %nonneg = icmp sge i32 %i, 0
  %r = and i1 %positive, %nonneg
  br i1 %r, label %size, label %exit
size:
  %enough = icmp ult i32 %n, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = and i32 %i, %n
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @unsigned_modulo(i32 noundef %i, i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @unsigned_modulo(
; CHECK: call void @observe(i1 true)
entry:
  %positive = icmp sgt i32 %n, 0
  %nonneg = icmp sge i32 %i, 0
  %r = and i1 %positive, %nonneg
  br i1 %r, label %size, label %exit
size:
  %enough = icmp ule i32 %n, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = urem i32 %i, %n
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @signed_modulo(i32 noundef %i, i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @signed_modulo(
; CHECK: call void @observe(i1 true)
entry:
  %positive = icmp sgt i32 %n, 0
  %nonneg = icmp sge i32 %i, 0
  %r = and i1 %positive, %nonneg
  br i1 %r, label %size, label %exit
size:
  %enough = icmp ule i32 %n, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = srem i32 %i, %n
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

define void @negative_modulo(i32 noundef %i, i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @negative_modulo(
; CHECK: call void @observe(i1 %ok)
entry:
  %positive = icmp sgt i32 %n, 0
  %nonneg = icmp sge i32 %i, -100
  %r = and i1 %positive, %nonneg
  br i1 %r, label %size, label %exit
size:
  %enough = icmp ule i32 %n, %len
  br i1 %enough, label %body, label %exit
body:
  %idx = srem i32 %i, %n
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

!java-method-compilation = !{!0}
!0 = !{}

; The actual Java-int seed: nonnegative n <= 46340, signed array length
; >= n*n, and the executed loop body has 0 <= i < n.
define i32 @java_square_loop(ptr %a, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @java_square_loop(
; CHECK: body:
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ult i32 %n, 46341
  br i1 %domain, label %size, label %exit
size:
  %square = mul i32 %n, %n
  %enough = icmp sge i32 %len, %square
  br i1 %enough, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %size ], [ %inc, %body ]
  %sum = phi i32 [ 0, %size ], [ %next, %body ]
  %more = icmp slt i32 %i, %n
  br i1 %more, label %body, label %exit
body:
  %idx = mul i32 %i, %i
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  %ptr = getelementptr i32, ptr %a, i32 %idx
  %v = load i32, ptr %ptr
  %next = add i32 %sum, %v
  %inc = add i32 %i, 1
  br label %loop
exit:
  %result = phi i32 [ 0, %entry ], [ 0, %size ], [ %sum, %loop ]
  ret i32 %result
}

; Truncating a square can discard high bits. A check is required even when a
; corresponding wide expression is ordered; casts are never simply stripped.
define void @cast_wrap(i64 noundef %x, i32 noundef %len) {
; CHECK-LABEL: @cast_wrap(
; CHECK: call void @observe(i1 %ok)
  %square = mul i64 %x, %x
  %idx = trunc i64 %square to i32
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  ret void
}

define void @zero_divisor(i32 noundef %x, i32 noundef %d) {
; CHECK-LABEL: @zero_divisor(
; CHECK: %idx = urem i32 %x, %d
; CHECK: call void @observe(i1 %ok)
  %idx = urem i32 %x, %d
  %ok = icmp ult i32 %idx, %d
  call void @observe(i1 %ok)
  ret void
}

define void @min_divisor(i32 noundef %x, i32 noundef range(i32 -2147483648, -1) %d) {
; CHECK-LABEL: @min_divisor(
; CHECK: %idx = srem i32 %x, %d
; CHECK: call void @observe(i1 %ok)
  %idx = srem i32 %x, %d
  %ok = icmp ult i32 %idx, 1
  call void @observe(i1 %ok)
  ret void
}

; Java long extension happens before multiplication. The source-domain
; relation must be transported through both nonnegative sign extensions.
define void @long_extended_square(i32 noundef %i, i32 noundef %n, i64 noundef %len) {
; CHECK-LABEL: @long_extended_square(
; CHECK: call void @observe(i1 true)
entry:
  %nr = icmp ult i32 %n, 46341
  %ir = icmp ult i32 %i, %n
  %r = and i1 %nr, %ir
  br i1 %r, label %size, label %exit
size:
  %nw = sext i32 %n to i64
  %bound = mul i64 %nw, %nw
  %enough = icmp ule i64 %bound, %len
  br i1 %enough, label %body, label %exit
body:
  %iw = sext i32 %i to i64
  %idx = mul i64 %iw, %iw
  %ok = icmp ult i64 %idx, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}
