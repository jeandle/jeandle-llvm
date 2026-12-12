; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s

declare void @observe(i1)
!java-method-compilation = !{}

define void @circular(i32 noundef %start, i32 noundef range(i32 0, -2147483648) %len, i32 noundef %count) {
; CHECK-LABEL: @circular(
; CHECK: call void @observe(i1 true)
entry:
  %inside = icmp ult i32 %start, %len
  br i1 %inside, label %preheader, label %exit
preheader:
  %last = add nsw i32 %len, -1
  br label %loop
loop:
  %pos = phi i32 [ %start, %preheader ], [ %next, %loop ]
  %i = phi i32 [ 0, %preheader ], [ %inc, %loop ]
  %ok = icmp ult i32 %pos, %len
  call void @observe(i1 %ok)
  %end = icmp eq i32 %last, %pos
  %succ = add nsw nuw i32 %pos, 1
  %next = select i1 %end, i32 0, i32 %succ
  %inc = add i32 %i, 1
  %more = icmp ult i32 %inc, %count
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; OSR can enter with an arbitrary seed. A previous iteration's successful
; access inside the loop must not establish a fact about the initial value.
define void @unchecked_seed(i32 noundef %start, i32 noundef range(i32 1, -2147483648) %len, i1 noundef %again) {
; CHECK-LABEL: @unchecked_seed(
; CHECK: call void @observe(i1 %ok)
entry:
  %last = sub nsw i32 %len, 1
  br label %loop
loop:
  %pos = phi i32 [ %start, %entry ], [ %next, %loop ]
  %ok = icmp ult i32 %pos, %len
  call void @observe(i1 %ok)
  %end = icmp eq i32 %pos, %last
  %succ = add i32 %pos, 1
  %next = select i1 %end, i32 0, i32 %succ
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
