; RUN: opt -passes=irce -irce-skip-profitability-checks -verify-each -S %s | FileCheck %s

; The range check and the unsigned latch bound prove that this increasing
; recurrence reaches its limit before unsigned wraparound.
define i8 @unsigned_inc() {
entry:
  br label %loop

loop:
  %i = phi i8 [ 0, %entry ], [ %next, %body ]
  %ok = icmp ult i8 %i, 100
  br i1 %ok, label %body, label %fail

body:
  %next = add i8 %i, 7
  %more = icmp ult i8 %next, 100
  br i1 %more, label %loop, label %exit

fail:
  ret i8 %i

exit:
  ret i8 %next
}

; CHECK-LABEL: define i8 @unsigned_inc(
; CHECK: %next = add nuw i8 %i, 7

; The limit is beyond the last residue reachable without wrapping.  IRCE must
; leave this update unflagged instead of inferring NUW from the loop shape.
define i8 @unsigned_wrap() {
entry:
  br label %loop

loop:
  %i = phi i8 [ 0, %entry ], [ %next, %body ]
  %ok = icmp ult i8 %i, 255
  br i1 %ok, label %body, label %fail

body:
  %next = add i8 %i, 7
  %more = icmp ult i8 %next, 255
  br i1 %more, label %loop, label %exit

fail:
  ret i8 %i

exit:
  ret i8 %next
}

; CHECK-LABEL: define i8 @unsigned_wrap(
; CHECK: %next = add i8 %i, 7

; A decreasing unsigned recurrence uses SUB with a positive constant.  Its
; lower and upper checks prove that the subtraction cannot underflow.
define i8 @unsigned_dec() {
entry:
  br label %loop

loop:
  %i = phi i8 [ 126, %entry ], [ %next, %body ]
  %low = icmp ugt i8 %i, 0
  %high = icmp ult i8 %i, 127
  %ok = and i1 %low, %high
  br i1 %ok, label %body, label %fail

body:
  %next = sub i8 %i, 7
  %more = icmp ugt i8 %next, 0
  br i1 %more, label %loop, label %exit

fail:
  ret i8 %i

exit:
  ret i8 %next
}

; CHECK-LABEL: define i8 @unsigned_dec(
; CHECK: %next = sub nuw i8 %i, 7
