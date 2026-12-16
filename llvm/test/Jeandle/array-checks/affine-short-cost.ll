; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -pass-remarks-missed=jeandle-affine-check-versioning -disable-output %s 2>&1 | FileCheck %s --check-prefix=REMARK

; A short-profile i32 descending Java loop needs only native register-width
; endpoint arithmetic. The target cost model decides whether wider guards
; amortize too; the AArch64 companion fixes that target-specific refusal.
declare void @effect(i64)

define i32 @short_descending(i32 noundef %end, i32 noundef %offset, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @short_descending(
 ; CHECK: loop.affine.check:
 ; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %{{.*}}affine.slow
 ; CHECK: %ok.affine.slow = icmp ult i32
 ; CHECK: loop:
 ; CHECK: br i1 true, label %body, label %fail
entry:
  %enter = icmp slt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail, !prof !2
body:
  %observed = sext i32 %index to i64
  call void @effect(i64 %observed)
  %next = add i32 %i, -2
  %again = icmp sgt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !0
fail:
  ret i32 -1
exit:
  ret i32 42
}

define i32 @single_trip(i32 noundef %end, i32 noundef %offset) {
; CHECK-LABEL: define i32 @single_trip(
 ; CHECK: loop:
 ; CHECK: %ok = icmp ult i32
 ; CHECK: br i1 %ok, label %body, label %fail
 ; REMARK: entry guard cost is not amortized by the estimated trip count
entry:
  %enter = icmp slt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, 16
  br i1 %ok, label %body, label %fail
body:
  %observed = sext i32 %index to i64
  call void @effect(i64 %observed)
  %next = add i32 %i, -2
  %again = icmp sgt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !1
fail:
  ret i32 -1
exit:
  ret i32 42
}

define i32 @short_wide_dynamic(i32 noundef %end, i64 noundef %wideoffset, i64 noundef %scale) {
; CHECK-LABEL: define i32 @short_wide_dynamic(
; CHECK: loop.affine.check:
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %{{.*}}affine.slow
; CHECK: %ok.affine.slow = icmp ult i64
; CHECK: loop:
; CHECK: br i1 true, label %body, label %fail
entry:
  %enter = icmp slt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %index = phi i64 [ %wideoffset, %preheader ], [ %index.next, %body ]
  %ok = icmp ult i64 %index, 16
  br i1 %ok, label %body, label %fail
body:
  call void @effect(i64 %index)
  %index.next = add i64 %index, %scale
  %next = add i32 %i, -2
  %again = icmp sgt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !0
fail:
  ret i32 -1
exit:
  ret i32 42
}

!0 = !{!"branch_weights", i32 7, i32 1}
!1 = !{!"branch_weights", i32 1, i32 1}
; An almost never taken check exit must not round eight visits down twice.
!2 = !{!"branch_weights", i32 1048575, i32 1}
!java-method-compilation = !{}

; The SCEV upper bound of two trips applies even without a latch profile.
define i32 @bounded_unprofiled(i32 noundef range(i32 -2, 0) %limit, i64 noundef %wideoffset, i64 noundef %scale) {
; CHECK-LABEL: define i32 @bounded_unprofiled(
; CHECK-NOT: affine.fast
; CHECK: br i1 %ok, label %body, label %fail
entry:
  %enter = icmp slt i32 %limit, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %index = phi i64 [ %wideoffset, %preheader ], [ %index.next, %body ]
  %ok = icmp ult i64 %index, 16
  br i1 %ok, label %body, label %fail
body:
  call void @effect(i64 %index)
  %index.next = add i64 %index, %scale
  %next = add nsw i32 %i, -1
  %again = icmp sgt i32 %next, %limit
  br i1 %again, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 42
}
