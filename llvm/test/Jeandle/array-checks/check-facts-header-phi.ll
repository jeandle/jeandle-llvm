; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s
;
; The latch test and the loop entry guard bound a header PHI below an
; invariant limit on every iteration. A derived index that can only be
; smaller, such as a right shift of the PHI, inherits that bound. The same
; premises hold for a constant stride as for a variable one.

declare void @observe(i1)

!java-method-compilation = !{!0}
!0 = !{}

; for (i = 0; i < len; i++) a[i >>> 1]
define void @shift1_len(i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @shift1_len(
; CHECK: call void @observe(i1 true)
entry:
  %enter = icmp slt i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %idx = lshr i32 %i, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %body
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %len
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; if (n < 0 || n > len) return; for (i = 0; i != n; i++) a[i >>> 1]
; The latch limit n is not the array length: the entry guard relates them.
define void @shift1_n_ne(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @shift1_n_ne(
; CHECK: call void @observe(i1 true)
entry:
  %bounded = icmp sle i32 %n, %len
  %pos = icmp sgt i32 %n, 0
  %enter = and i1 %bounded, %pos
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %idx = lshr i32 %i, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %body
body:
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; for (i = s; i != len; i++) a[i]: a non-constant start below the limit
define void @ne1_varstart(i32 noundef range(i32 0, -2147483648) %s, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @ne1_varstart(
; CHECK: call void @observe(i1 true)
entry:
  %enter = icmp ult i32 %s, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ %s, %entry ], [ %next, %body ]
  %ok = icmp ult i32 %i, %len
  call void @observe(i1 %ok)
  br label %body
body:
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %len
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; if (n < 0 || n >= len) return; for (i = 0; i < n; i += 2) a[i]
; n < len keeps the last update of a constant stride from wrapping.
define void @stride2_n_strict(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @stride2_n_strict(
; CHECK: call void @observe(i1 true)
entry:
  %bounded = icmp ult i32 %n, %len
  %pos = icmp sgt i32 %n, 0
  %enter = and i1 %bounded, %pos
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %ok = icmp ult i32 %i, %len
  call void @observe(i1 %ok)
  br label %body
body:
  %next = add i32 %i, 2
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; The same loop with a shifted index
define void @shift1_stride2_strict(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @shift1_stride2_strict(
; CHECK: call void @observe(i1 true)
entry:
  %bounded = icmp ult i32 %n, %len
  %pos = icmp sgt i32 %n, 0
  %enter = and i1 %bounded, %pos
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %idx = lshr i32 %i, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %body
body:
  %next = add i32 %i, 2
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; The start is not known to be below the length.
define void @shift1_unguarded(i32 noundef range(i32 0, -2147483648) %start, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @shift1_unguarded(
; CHECK: call void @observe(i1 %ok)
entry:
  %enter = icmp sgt i32 %len, 100
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %body ]
  %idx = lshr i32 %i, 1
  %ok = icmp ult i32 %idx, %len
  call void @observe(i1 %ok)
  br label %body
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %len
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; With n <= len the last update of a stride of two may wrap.
define void @stride2_n_len(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @stride2_n_len(
; CHECK: call void @observe(i1 %ok)
entry:
  %bounded = icmp ule i32 %n, %len
  %pos = icmp sgt i32 %n, 0
  %enter = and i1 %bounded, %pos
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %ok = icmp ult i32 %i, %len
  call void @observe(i1 %ok)
  br label %body
body:
  %next = add i32 %i, 2
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; An odd length is never reached by a stride of two: the induction wraps.
define void @stride2_len_ne(i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @stride2_len_ne(
; CHECK: call void @observe(i1 %ok)
entry:
  %enter = icmp sgt i32 %len, 1
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %ok = icmp ult i32 %i, %len
  call void @observe(i1 %ok)
  br label %body
body:
  %next = add i32 %i, 2
  %done = icmp eq i32 %next, %len
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; A shift amount that is not below the bit width is poison, not a smaller index.
define void @shift1_poison(i32 noundef range(i32 0, 64) %k, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @shift1_poison(
; CHECK: call void @observe(i1 %ok)
; CHECK: call void @observe(i1 %poison)
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %idx = lshr i32 %i, %k
  %ok = icmp ult i32 %idx, %len
  %wide = lshr i32 %i, 32
  %poison = icmp ult i32 %wide, %len
  call void @observe(i1 %ok)
  call void @observe(i1 %poison)
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %len
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; for (i = s; s <u len; i < len; i++) a[i]
define void @slt_varstart(i32 noundef range(i32 0, -2147483648) %s, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define void @slt_varstart(
; CHECK: call void @observe(i1 true)
entry:
  %enter = icmp ult i32 %s, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ %s, %entry ], [ %next, %latch ]
  %ok = icmp ult i32 %i, %len
  call void @observe(i1 %ok)
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %len
  br i1 %more, label %loop, label %exit
exit:
  ret void
}
