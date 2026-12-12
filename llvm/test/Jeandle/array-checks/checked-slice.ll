; RUN: opt -passes=pre-pea-full-unroll -verify-each -S %s | FileCheck %s --check-prefix=PEEL
; RUN: opt -passes=pre-pea-full-unroll -jeandle-optimize-checks=false -verify-each -S %s | FileCheck %s --check-prefix=KEEP
; RUN: opt -passes=jeandle-check-optimization -jeandle-affine-check-versioning=false -verify-each -S %s | FileCheck %s

declare void @observe(i1)
!java-method-compilation = !{}

; Both the remaining slice and the induction update have signed Java semantics.
define void @stride(i32 noundef range(i32 0, -2147483648) %len, i32 noundef %offset, i32 noundef %n, i32 noundef %step) !prof !1 {
; PEEL-LABEL: @stride(
; PEEL-NOT: call void @observe(i1 %
; PEEL: call void @observe(i1 true)
; PEEL-NOT: call void @observe(i1 %
; PEEL: }
; KEEP-LABEL: @stride(
; KEEP: call void @observe(i1 %
; CHECK-LABEL: @stride(
; CHECK: call void @observe(i1 true)
entry:
  %start = icmp sge i32 %offset, 0
  br i1 %start, label %bound, label %exit
bound:
  %fits = icmp ult i32 %n, 10001
  br i1 %fits, label %stride, label %exit
stride:
  %small = icmp ult i32 %step, 100
  br i1 %small, label %slice, label %exit
slice:
  %remaining = sub i32 %len, %offset
  %in = icmp sle i32 %n, %remaining
  br i1 %in, label %test, label %exit
test:
  %nonempty = icmp sgt i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %test ], [ %next, %loop ]
  %index = add i32 %offset, %i
  %ok = icmp ult i32 %index, %len, !jeandle.range.check !0
  call void @observe(i1 %ok)
  %next = add i32 %i, %step
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit, !prof !2
exit:
  ret void
}

define void @unit(i32 noundef range(i32 0, -2147483648) %len, i32 noundef range(i32 0, -2147483648) %offset, i32 noundef range(i32 0, -2147483648) %n) {
; CHECK-LABEL: @unit(
; CHECK: call void @observe(i1 true)
entry:
  %remaining = sub nsw i32 %len, %offset
  %in = icmp sle i32 %n, %remaining
  br i1 %in, label %test, label %exit
test:
  %nonempty = icmp ne i32 %n, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %test ], [ %next, %loop ]
  %index = add nuw nsw i32 %i, %offset
  %ok = icmp ult i32 %index, %len
  call void @observe(i1 %ok)
  %next = add nuw nsw i32 %i, 1
  %again = icmp ne i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

; A large increment can send the next iteration to a negative index.
define void @overflow(i32 noundef range(i32 0, -2147483648) %len, i32 noundef range(i32 0, -2147483648) %offset, i32 noundef range(i32 2, -2147483648) %n, i32 noundef range(i32 1, -2147483648) %step) !prof !1 {
; PEEL-LABEL: @overflow(
; PEEL: call void @observe(i1 %
; CHECK-LABEL: @overflow(
; CHECK: call void @observe(i1 %ok)
entry:
  %remaining = sub i32 %len, %offset
  %in = icmp sle i32 %n, %remaining
  br i1 %in, label %loop, label %exit
loop:
  %i = phi i32 [ 1, %entry ], [ %next, %loop ]
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, %len, !jeandle.range.check !0
  call void @observe(i1 %ok)
  %next = add i32 %i, %step
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit, !prof !2
exit:
  ret void
}

; A signed length difference alone does not constrain a negative offset.
define void @unchecked_offset(i32 noundef range(i32 0, -2147483648) %len, i32 noundef %offset, i32 noundef range(i32 1, 10001) %n, i32 noundef range(i32 1, 100) %step) {
; CHECK-LABEL: @unchecked_offset(
; CHECK: call void @observe(i1 %ok)
entry:
  %remaining = sub i32 %len, %offset
  %in = icmp sle i32 %n, %remaining
  br i1 %in, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %index = add i32 %offset, %i
  %ok = icmp ult i32 %index, %len
  call void @observe(i1 %ok)
  %next = add i32 %i, %step
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

; A vector predicate can reach the unroller after combining scalar accesses.
define void @vector_index(<2 x i32> noundef %len, <2 x i32> noundef %offset, i32 noundef %count) !prof !1 {
; PEEL-LABEL: @vector_index(
; PEEL: icmp ult <2 x i32>
entry:
  br label %loop
loop:
  %i = phi <2 x i32> [ zeroinitializer, %entry ], [ %next, %loop ]
  %index = add <2 x i32> %i, %offset
  %ok = icmp ult <2 x i32> %index, %len, !jeandle.range.check !0
  %lane = extractelement <2 x i1> %ok, i32 0
  call void @observe(i1 %lane)
  %next = add <2 x i32> %i, <i32 1, i32 2>
  %first = extractelement <2 x i32> %next, i32 0
  %again = icmp ult i32 %first, %count
  br i1 %again, label %loop, label %exit, !prof !2
exit:
  ret void
}

!0 = !{}
!1 = !{!"function_entry_count", i64 1000}
!2 = !{!"branch_weights", i32 5, i32 1}
