; RUN: sed 's/i32 5999, i32 6001/i32 1, i32 9/' %s | opt -passes='loop-simplify,lcssa,jeandle-constrained-main-checks' -verify-each -S | FileCheck %s --check-prefix=TEN
;
; A 1 in 10 exit rate lies outside the short-loop window.
; TEN-LABEL: define i32 @single(
; TEN-NOT: @llvm.umin
; TEN: }

; RUN: opt -passes='loop-simplify,lcssa,jeandle-constrained-main-checks' -jeandle-constrained-main-checks=false -verify-each -S %s | FileCheck %s --check-prefix=DISABLED
; RUN: opt -passes='loop-simplify,lcssa,jeandle-constrained-main-checks' -verify-each -S %s | FileCheck %s --check-prefix=PEEL
; RUN: opt -passes='loop-simplify,lcssa,jeandle-constrained-main-checks' -verify-each -S %s | FileCheck %s --check-prefix=RECOVERY
; RUN: opt -passes='loop-simplify,lcssa,jeandle-constrained-main-checks,instcombine,simplifycfg' -verify-each -S %s | FileCheck %s
;
; An arbitrary OSR local needs its own entry proof. The short-profile main
; retains the original checked recovery, including accumulated values.
declare void @effect(i32)

define i32 @single(i32 noundef %start, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length, ptr %a) {
; CHECK-LABEL: define i32 @single(
; CHECK: call i32 @llvm.umin.i32
; CHECK: loop:
; CHECK-NOT: icmp ult i32
; CHECK: load i32
; CHECK: icmp ult i32
; CHECK: fail:
; CHECK-NOT: load i32
; CHECK: call void @effect
entry:
  %enter = icmp slt i32 %start, %n
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %sum = phi i32 [ 0, %preheader ], [ %updated, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail
body:
  %ptr = getelementptr i32, ptr %a, i32 %i
  %value = load i32, ptr %ptr
  %updated = add i32 %sum, %value
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !0
fail:
  call void @effect(i32 %sum)
  ret i32 %i
exit:
  %result = phi i32 [ 0, %entry ], [ %updated, %body ]
  ret i32 %result
}

define i32 @two(i32 noundef %start, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length, i32 noundef range(i32 0, -2147483648) %otherlength, ptr %a, ptr %b) {
; CHECK-LABEL: define i32 @two(
; CHECK: call i32 @llvm.umin.i32
; CHECK: loop:
; CHECK-NOT: br i1
; CHECK: load i32
; CHECK: store i32
; CHECK: icmp ult i32
; CHECK: loop.postloop:
; CHECK: icmp ult i32
; CHECK: other.postloop:
; CHECK: load i32
; CHECK-NOT: store i32
; CHECK: br label %otherfail
entry:
  %enter = icmp slt i32 %start, %n
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %other, label %fail
other:
  %ptr = getelementptr i32, ptr %a, i32 %i
  %value = load i32, ptr %ptr
  %otherok = icmp ult i32 %i, %otherlength
  br i1 %otherok, label %body, label %otherfail
body:
  %out = getelementptr i32, ptr %b, i32 %i
  store i32 %value, ptr %out
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !0
fail:
  ret i32 -1
otherfail:
  call void @effect(i32 %value)
  ret i32 %i
exit:
  ret i32 42
}

!0 = !{!"branch_weights", i32 5999, i32 6001}
!java-method-compilation = !{}

define i32 @unguarded(i32 noundef %start, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length, ptr %a) {
; CHECK-LABEL: define i32 @unguarded(
; CHECK-NOT: @llvm.umin
; CHECK: %ok = icmp ult i32
entry:
  %enter = icmp ne i32 %start, %n
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %sum = phi i32 [ 0, %preheader ], [ %updated, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail
body:
  %ptr = getelementptr i32, ptr %a, i32 %i
  %value = load i32, ptr %ptr
  %updated = add i32 %sum, %value
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !0
fail:
  call void @effect(i32 %sum)
  ret i32 %i
exit:
  %result = phi i32 [ 0, %entry ], [ %updated, %body ]
  ret i32 %result
}

define i32 @stride_two(i32 noundef %start, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length, ptr %a) {
; CHECK-LABEL: define i32 @stride_two(
; CHECK-NOT: @llvm.umin
; CHECK: %ok = icmp ult i32
entry:
  %enter = icmp slt i32 %start, %n
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %sum = phi i32 [ 0, %preheader ], [ %updated, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail
body:
  %ptr = getelementptr i32, ptr %a, i32 %i
  %value = load i32, ptr %ptr
  %updated = add i32 %sum, %value
  %next = add i32 %i, 2
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !0
fail:
  call void @effect(i32 %sum)
  ret i32 %i
exit:
  %result = phi i32 [ 0, %entry ], [ %updated, %body ]
  ret i32 %result
}

define i32 @unbounded_length(i32 noundef %start, i32 noundef %n, i32 noundef %length, ptr %a) {
; CHECK-LABEL: define i32 @unbounded_length(
; CHECK-NOT: @llvm.umin
; CHECK: %ok = icmp ult i32
entry:
  %enter = icmp slt i32 %start, %n
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %sum = phi i32 [ 0, %preheader ], [ %updated, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail
body:
  %ptr = getelementptr i32, ptr %a, i32 %i
  %value = load i32, ptr %ptr
  %updated = add i32 %sum, %value
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !0
fail:
  call void @effect(i32 %sum)
  ret i32 %i
exit:
  %result = phi i32 [ 0, %entry ], [ %updated, %body ]
  ret i32 %result
}

define i32 @one_trip_profile(i32 noundef %start, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length, ptr %a) {
; CHECK-LABEL: define i32 @one_trip_profile(
; CHECK-NOT: @llvm.umin
; CHECK: %ok = icmp ult i32
entry:
  %enter = icmp slt i32 %start, %n
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %sum = phi i32 [ 0, %preheader ], [ %updated, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail
body:
  %ptr = getelementptr i32, ptr %a, i32 %i
  %value = load i32, ptr %ptr
  %updated = add i32 %sum, %value
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !1
fail:
  call void @effect(i32 %sum)
  ret i32 %i
exit:
  %result = phi i32 [ 0, %entry ], [ %updated, %body ]
  ret i32 %result
}

!1 = !{!"branch_weights", i32 99, i32 1}

; RECOVERY-LABEL: define i32 @single(
; RECOVERY: loop.postloop:
; RECOVERY: br i1 false, label %body.postloop, label %
; RECOVERY-LABEL: define i32 @two(
; RECOVERY: other.postloop:
; RECOVERY: %value.postloop = load i32
; RECOVERY: br i1 false, label %body.postloop, label %

define i32 @two_prefix(i32 noundef %start, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length, i32 noundef range(i32 0, -2147483648) %otherlength, ptr %a, ptr %b) {
entry:
  %enter = icmp slt i32 %start, %n
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %other, label %fail
other:
  %ptr = getelementptr i32, ptr %a, i32 %i
  %value = load i32, ptr %ptr
  call void @effect(i32 %value)
  %otherok = icmp ult i32 %i, %otherlength
  br i1 %otherok, label %body, label %otherfail
body:
  %out = getelementptr i32, ptr %b, i32 %i
  store i32 %value, ptr %out
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !0
fail:
  ret i32 -1
otherfail:
  call void @effect(i32 %value)
  ret i32 %i
exit:
  ret i32 42
}

; RECOVERY-LABEL: define i32 @two_prefix(
; RECOVERY: other.postloop:
; RECOVERY: %value.postloop = load i32
; RECOVERY: call void @effect(i32 %value.postloop)
; RECOVERY: br i1 false, label %body.postloop, label %

; PEEL-LABEL: define i32 @single(
; PEEL: loop.peel:
; PEEL: %ok.peel = icmp ult i32
; PEEL: br i1 %ok.peel
; PEEL: loop.peel{{[0-9]+}}:
; PEEL: %ok.peel{{[0-9]+}} = icmp ult i32
; PEEL: br i1 %ok.peel{{[0-9]+}}
; PEEL: call i32 @llvm.umin.i32

; DISABLED-LABEL: define i32 @single(
; DISABLED-NOT: .peel
; DISABLED: %ok = icmp ult i32
; DISABLED: br i1 %ok
; DISABLED-LABEL: define i32 @two(
; DISABLED-NOT: .peel
; DISABLED: %ok = icmp ult i32
; DISABLED: %otherok = icmp ult i32
