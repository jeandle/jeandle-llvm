; RUN: opt -passes=irce -verify-each -S %s | FileCheck %s

; The latch compares 1, 2, ... against the limit, but computing 1 from
; INT_MIN requires a wrapping add. The checked suffix must still be split.
define i32 @increasing(i32 %limit, i32 range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define i32 @increasing(
; CHECK: br i1 true, label %body,
; CHECK: %test = add i32 %raw, -2147483647
; CHECK: %ok.postloop = icmp ult i32
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %loop, label %empty

empty:
  ret i32 -1

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %raw = phi i32 [ -2147483648, %entry ], [ %adv, %body ]
  %ok = icmp ult i32 %i, %len
  br i1 %ok, label %body, label %fail, !prof !0

body:
  %next = add i32 %i, 1
  %adv = add i32 %raw, 1
  %test = add i32 %raw, -2147483647
  %more = icmp slt i32 %test, %limit
  br i1 %more, label %loop, label %exit, !prof !0

fail:
  ret i32 %i

exit:
  ret i32 %test
}

; The latch compares -1, -2, ... against -64. Each subtraction wraps.
; Here the range check is retained in the prefix.
define i32 @decreasing(i32 range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define i32 @decreasing(
; CHECK: br i1 true, label %body,
; CHECK: %test = sub i32 %raw, -2147483648
; CHECK: %ok.preloop = icmp ult i32
entry:
  br label %loop

loop:
  %i = phi i32 [ 63, %entry ], [ %next, %body ]
  %raw = phi i32 [ 2147483647, %entry ], [ %adv, %body ]
  %ok = icmp ult i32 %i, %len
  br i1 %ok, label %body, label %fail, !prof !0

body:
  %next = sub i32 %i, 1
  %adv = sub i32 %raw, 1
  %test = sub i32 %raw, -2147483648
  %more = icmp sgt i32 %test, -64
  br i1 %more, label %loop, label %exit, !prof !0

fail:
  ret i32 %i

exit:
  ret i32 %test
}

!0 = !{!"branch_weights", i32 127, i32 1}
