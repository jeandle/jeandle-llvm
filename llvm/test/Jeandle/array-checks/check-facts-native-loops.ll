; Rotated and flagged induction shapes reaching the Java check consumer.
; Every access is redundant under the stated native-width premises.
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s

declare void @observe(i1)

define void @rotated_flags(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @rotated_flags(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %bound = mul nuw nsw i32 %n, %n
  %enough = icmp uge i32 %len, %bound
  br i1 %enough, label %start, label %exit
start:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %start ], [ %next, %latch ]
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

define void @rotated_plain(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @rotated_plain(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %bound = mul nuw nsw i32 %n, %n
  %enough = icmp uge i32 %len, %bound
  br i1 %enough, label %start, label %exit
start:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %start ], [ %next, %latch ]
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

define void @top_flags(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @top_flags(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %bound = mul nuw nsw i32 %n, %n
  %enough = icmp uge i32 %len, %bound
  br i1 %enough, label %start, label %exit
start:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %start ], [ %next, %latch ]
  %more = icmp ult i32 %iv, %n
  br i1 %more, label %body, label %exit
body:
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add nuw nsw i32 %iv, 1
  br label %loop
exit:
  ret void
}

define void @top_plain(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @top_plain(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %bound = mul nuw nsw i32 %n, %n
  %enough = icmp uge i32 %len, %bound
  br i1 %enough, label %start, label %exit
start:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %start ], [ %next, %latch ]
  %more = icmp ult i32 %iv, %n
  br i1 %more, label %body, label %exit
body:
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add i32 %iv, 1
  br label %loop
exit:
  ret void
}

define void @rotated_long_flags(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @rotated_long_flags(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul nuw nsw i64 %nw, %nw
  %enough = icmp uge i64 %lw, %bound
  br i1 %enough, label %start, label %exit
start:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %start ], [ %next, %latch ]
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

define void @rotated_long_plain(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @rotated_long_plain(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul nuw nsw i64 %nw, %nw
  %enough = icmp uge i64 %lw, %bound
  br i1 %enough, label %start, label %exit
start:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %start ], [ %next, %latch ]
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

define void @top_long_plain(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @top_long_plain(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %nw = zext i32 %n to i64
  %lw = zext i32 %len to i64
  %bound = mul nuw nsw i64 %nw, %nw
  %enough = icmp uge i64 %lw, %bound
  br i1 %enough, label %start, label %exit
start:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %start ], [ %next, %latch ]
  %more = icmp ult i32 %iv, %n
  br i1 %more, label %body, label %exit
body:
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add i32 %iv, 1
  br label %loop
exit:
  ret void
}
!java-method-compilation = !{!0}
!0 = !{}

; Removing the independent signed bound must not let nsw certify itself.
define void @unknown_signed_update(i32 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @unknown_signed_update(
; CHECK: call void @observe(i1 %ok)
entry:
  %nonzero = icmp ne i32 %n, 0
  br i1 %nonzero, label %size, label %exit
size:
  %bound = mul i32 %n, %n
  %enough = icmp uge i32 %len, %bound
  br i1 %enough, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %size ], [ %next, %latch ]
  %idx = mul i32 %iv, %iv
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add nsw i32 %iv, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; A long controller must have its own native no-poison proof too.
define void @unknown_long_update(i64 noundef %n, i64 noundef %len) {
; CHECK-LABEL: @unknown_long_update(
; CHECK: call void @observe(i1 %ok)
entry:
  %nonzero = icmp ne i64 %n, 0
  br i1 %nonzero, label %size, label %exit
size:
  %bound = mul i64 %n, %n
  %enough = icmp uge i64 %len, %bound
  br i1 %enough, label %loop, label %exit
loop:
  %iv = phi i64 [ 0, %size ], [ %next, %latch ]
  %idx = mul i64 %iv, %iv
  %ok = icmp ult i64 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add nsw i64 %iv, 1
  %done = icmp eq i64 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; A signed extension of a negative native operand is not an unsigned identity.
define void @negative_extension(i32 noundef %x, i32 noundef %len) {
; CHECK-LABEL: @negative_extension(
; CHECK: call void @observe(i1 %ok)
entry:
  %wide = sext i32 %x to i64
  %lw = zext i32 %len to i64
  %fits = icmp slt i64 %wide, %lw
  br i1 %fits, label %body, label %exit
body:
  %ok = icmp ult i32 %x, %len
  call void @observe(i1 %ok)
  ret void
exit:
  ret void
}

; The controller limit must be stable across uses and iterations.
define void @undefined_limit(i32 %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @undefined_limit(
; CHECK: call void @observe(i1 %ok)
entry:
  %domain = icmp ule i32 %n, 46340
  br i1 %domain, label %size, label %exit
size:
  %bound = mul nuw nsw i32 %n, %n
  %enough = icmp uge i32 %len, %bound
  br i1 %enough, label %start, label %exit
start:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %start ], [ %next, %latch ]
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

; Widened controllers still feed native Java-int multiplication after trunc.
define void @wide_controller(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: @wide_controller(
; CHECK: call void @observe(i1 true)
entry:
  %domain = icmp ult i32 %n, 46341
  br i1 %domain, label %size, label %exit
size:
  %bound = mul nuw nsw i32 %n, %n
  %enough = icmp uge i32 %len, %bound
  %nonempty = icmp ne i32 %n, 0
  %enter = and i1 %enough, %nonempty
  %limit = zext i32 %n to i64
  br i1 %enter, label %loop, label %exit
loop:
  %iv = phi i64 [ 0, %size ], [ %next, %latch ]
  %native = trunc i64 %iv to i32
  %idx = mul i32 %native, %native
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add nuw nsw i64 %iv, 1
  %done = icmp eq i64 %next, %limit
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; A 64-bit square may itself wrap: n=2^32 makes the size bound zero.
; The native truncation cannot be erased from the access in this domain.
define void @wide_square_wrap(i64 noundef %n, i32 noundef %len) {
; CHECK-LABEL: @wide_square_wrap(
; CHECK: call void @observe(i1 %ok)
entry:
  %domain = icmp ule i64 %n, 4294967296
  br i1 %domain, label %size, label %exit
size:
  %bound = mul i64 %n, %n
  %lw = zext i32 %len to i64
  %enough = icmp uge i64 %lw, %bound
  %nonempty = icmp ne i64 %n, 0
  %enter = and i1 %enough, %nonempty
  br i1 %enter, label %loop, label %exit
loop:
  %iv = phi i64 [ 0, %size ], [ %next, %latch ]
  %native = trunc i64 %iv to i32
  %idx = mul i32 %native, %native
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add nuw nsw i64 %iv, 1
  %done = icmp eq i64 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}
