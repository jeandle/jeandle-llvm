; REQUIRES: native
; RUN: opt -passes=irce -verify-each -S %s -o %t
; RUN: FileCheck %s < %t
; RUN: lli %s
; RUN: lli %t
; RUN: opt -passes='default<O3>' -verify-each %t | lli

; The first iteration starts beyond the inclusive bound.
define i8 @inverted() {
; CHECK-LABEL: define i8 @inverted(
; CHECK: br i1 %ok, label %body, label %fail
; CHECK: %next = add i8 %i,
entry:
  br label %loop

loop:
  %i = phi i8 [ 126, %entry ], [ %next, %body ]
  %ok = icmp ult i8 %i, 127
  br i1 %ok, label %body, label %fail, !prof !0

body:
  %next = add i8 %i, 7
  %done = icmp sgt i8 %next, 120
  br i1 %done, label %exit, label %loop, !prof !1

fail:
  ret i8 %i

exit:
  ret i8 %next
}

; The last increment can jump across the signed maximum.
define i8 @increasing() {
; CHECK-LABEL: define i8 @increasing(
; CHECK: br i1 %ok, label %body, label %fail
; CHECK: %next = add i8 %i,
entry:
  br label %loop

loop:
  %i = phi i8 [ 126, %entry ], [ %next, %body ]
  %ok = icmp ult i8 %i, 127
  br i1 %ok, label %body, label %fail, !prof !0

body:
  %next = add i8 %i, 7
  %done = icmp slt i8 %next, 127
  br i1 %done, label %loop, label %exit, !prof !0

fail:
  ret i8 %i

exit:
  ret i8 %next
}

; The last decrement can jump across the signed minimum.
define i8 @decreasing() {
; CHECK-LABEL: define i8 @decreasing(
; CHECK: br i1 %ok, label %body, label %fail
; CHECK: %next = add i8 %i,
entry:
  br label %loop

loop:
  %i = phi i8 [ -127, %entry ], [ %next, %body ]
  %idx = add i8 %i, 127
  %ok = icmp ult i8 %idx, 127
  br i1 %ok, label %body, label %fail, !prof !0

body:
  %next = add i8 %i, -7
  %done = icmp sgt i8 %next, -128
  br i1 %done, label %loop, label %exit, !prof !0

fail:
  ret i8 %i

exit:
  ret i8 %next
}

define i32 @main() {
  %a = call i8 @inverted()
  %b = call i8 @increasing()
  %c = call i8 @decreasing()
  %a.ok = icmp eq i8 %a, -123
  %b.ok = icmp eq i8 %b, -123
  %c.ok = icmp eq i8 %c, 122
  %ab = and i1 %a.ok, %b.ok
  %all = and i1 %ab, %c.ok
  %status = select i1 %all, i32 0, i32 1
  ret i32 %status
}

!0 = !{!"branch_weights", i32 127, i32 1}
!1 = !{!"branch_weights", i32 1, i32 127}
