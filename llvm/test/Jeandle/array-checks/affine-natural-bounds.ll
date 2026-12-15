; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning,verify<loops>,verify<domtree>,verify<memoryssa>' -verify-each -S %s | FileCheck %s

declare void @effect(i32)

; A rotated inclusive countdown tests the current IV, before the decrement.
define i32 @down(i32 noundef %start, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @down(
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %ok.affine.slow = icmp ult i32
; CHECK: loop:
; CHECK: br i1 true, label %body, label %fail
; CHECK: %more = icmp sgt i32 %i, %limit
entry:
  %skip = icmp slt i32 %start, %limit
  br i1 %skip, label %exit, label %ph
ph:
  br label %loop
loop:
  %i = phi i32 [ %start, %ph ], [ %next, %body ]
  call void @effect(i32 %i)
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail, !prof !0
body:
  %next = add i32 %i, -1
  %more = icmp sgt i32 %i, %limit
  br i1 %more, label %loop, label %exit, !prof !1
fail:
  ret i32 %i
exit:
  ret i32 -1
}

; A dynamic signed stride only needs a conservative endpoint. The guard
; must also prove the last update cannot wrap back into the loop.
define i32 @stride(i32 noundef %start, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length, i32 noundef %step) {
; CHECK-LABEL: define i32 @stride(
; CHECK-NOT: div i
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %ok.affine.slow = icmp ult i32
; CHECK: %next.affine.slow = add i32 %i.affine.slow, %step
; CHECK: loop:
; CHECK: br i1 true, label %body, label %fail
; CHECK: %next = add nsw i32 %i, %step
; CHECK: %more = icmp sgt i32 %limit, %next
entry:
  %skip = icmp sge i32 %start, %limit
  br i1 %skip, label %exit, label %ph
ph:
  br label %loop
loop:
  %i = phi i32 [ %start, %ph ], [ %next, %body ]
  call void @effect(i32 %i)
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail, !prof !0
body:
  %next = add i32 %i, %step
  %more = icmp sgt i32 %limit, %next
  br i1 %more, label %loop, label %exit, !prof !1
fail:
  ret i32 %i
exit:
  ret i32 -1
}

define i32 @descending_stride(i32 noundef %start, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length, i32 noundef %step) {
; CHECK-LABEL: define i32 @descending_stride(
; CHECK-NOT: div i
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %ok.affine.slow = icmp ult i32
; CHECK: loop:
; CHECK: br i1 true, label %body, label %fail
; CHECK: %next = add nsw i32 %i, %step
; CHECK: %done = icmp slt i32 %next, %limit
entry:
  br label %loop
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %body ]
  %scaled = shl i32 %i, 1
  %index = add i32 %scaled, 3
  call void @effect(i32 %index)
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail, !prof !0
body:
  %next = add i32 %i, %step
  %done = icmp slt i32 %next, %limit
  br i1 %done, label %exit, label %loop, !prof !2
fail:
  ret i32 %index
exit:
  ret i32 -1
}

!0 = !{!"branch_weights", i32 1048575, i32 1}
!1 = !{!"branch_weights", i32 1023, i32 1}
!2 = !{!"branch_weights", i32 1, i32 1023}
!java-method-compilation = !{}
