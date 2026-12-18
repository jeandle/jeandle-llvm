; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S %s | FileCheck %s

declare void @effect(i64)

; CHECK-LABEL: define i32 @cold_conditional
; CHECK-NOT: affine.fast
; CHECK: br i1 %ok, label %body, label %fail
define i32 @cold_conditional(i32 noundef %selector, i32 noundef %end, i32 noundef %offset, i32 noundef range(i32 0, -2147483648) %length) {
entry:
  %enter = icmp slt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %key = and i32 %i, 1023
  %rare = icmp eq i32 %key, %selector
  br i1 %rare, label %conditional, label %body, !prof !2
conditional:
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %observed = sext i32 %i to i64
  call void @effect(i64 %observed)
  %next = add i32 %i, -2
  %again = icmp sgt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !0
fail:
  ret i32 -1
exit:
  ret i32 42
}

; Existing clones leave room for the body instructions alone. Its deopt
; bundle consumes the remaining budget on a repeated pass invocation.
define i32 @clone_budget(i32 noundef %end, i32 noundef %offset) !jeandle.affine.clone.cost !3 {
; CHECK-LABEL: define i32 @clone_budget
; CHECK-NOT: affine.fast
; CHECK: br i1 %ok, label %body, label %fail
entry:
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, 100
  br i1 %ok, label %body, label %fail
body:
  call void @effect(i64 0) [ "deopt"(i32 %index, i32 %i, i32 %offset, i32 %end) ]
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 42
}

!3 = !{i32 390}
!0 = !{!"branch_weights", i32 7, i32 1}
!2 = !{!"branch_weights", i32 1, i32 1000000}
!java-method-compilation = !{}
