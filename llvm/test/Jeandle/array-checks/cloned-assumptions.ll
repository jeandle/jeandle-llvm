; RUN: opt -passes='loop-simplify,lcssa,print<assumptions>,jeandle-constrained-main-checks,jeandle-affine-check-versioning,instsimplify' -verify-each -S %s | FileCheck %s
;
; Populate the cache before cloning. Each copy has a distinct volatile load,
; so InstSimplify needs the corresponding remapped assumption to fold x < 16.

declare void @llvm.assume(i1)

; CHECK-LABEL: @affine(
; CHECK: call void @llvm.assume(i1 %valid.affine.slow)
; CHECK-NEXT: store i32 1, ptr %out
; CHECK: call void @llvm.assume(i1 %valid)
; CHECK-NEXT: store i32 1, ptr %out
define i32 @affine(ptr %in, ptr %out, i32 noundef %start, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %len) {
entry:
  br label %loop
loop:
  %tick = phi i32 [ %start, %entry ], [ %next, %body ]
  %idx = mul i32 %tick, 3
  %x = load volatile i32, ptr %in
  %valid = icmp ult i32 %x, 8
  call void @llvm.assume(i1 %valid)
  %test = icmp ult i32 %x, 16
  %masked = zext i1 %test to i32
  store i32 %masked, ptr %out
  %ok = icmp ult i32 %idx, %len
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %tick, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit, !prof !0
fail:
  ret i32 %tick
exit:
  ret i32 -1
}

; CHECK-LABEL: @prefix(
; CHECK: call void @llvm.assume(i1 %valid)
; CHECK-NEXT: store i32 1, ptr %out
; CHECK: call void @llvm.assume(i1 %valid.postloop)
; CHECK-NEXT: store i32 1, ptr %out
define i32 @prefix(ptr %in, ptr %out, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %len) {
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
empty:
  ret i32 -1
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %idx = mul i32 %i, 3
  %x = load volatile i32, ptr %in
  %valid = icmp ult i32 %x, 8
  call void @llvm.assume(i1 %valid)
  %test = icmp ult i32 %x, 16
  %masked = zext i1 %test to i32
  store i32 %masked, ptr %out
  %ok = icmp ult i32 %idx, %len
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit, !prof !0
fail:
  ret i32 %i
exit:
  ret i32 %next
}

; CHECK-LABEL: @constrained(
; CHECK: call void @llvm.assume(i1 %valid.peel)
; CHECK-NEXT: store i32 1, ptr %out
; CHECK: call void @llvm.assume(i1 %valid.peel{{[0-9]+}})
; CHECK-NEXT: store i32 1, ptr %out
; CHECK: call void @llvm.assume(i1 %valid)
; CHECK-NEXT: store i32 1, ptr %out
; CHECK: call void @llvm.assume(i1 %valid.postloop)
; CHECK-NEXT: store i32 1, ptr %out
define i32 @constrained(ptr %in, ptr %out, i32 noundef %start, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length) {
entry:
  %enter = icmp slt i32 %start, %n
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %x = load volatile i32, ptr %in
  %valid = icmp ult i32 %x, 8
  call void @llvm.assume(i1 %valid)
  %test = icmp ult i32 %x, 16
  %masked = zext i1 %test to i32
  store i32 %masked, ptr %out
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !1
fail:
  ret i32 %i
exit:
  ret i32 -1
}

!java-method-compilation = !{}
!0 = !{!"branch_weights", i32 127, i32 1}
!1 = !{!"branch_weights", i32 5999, i32 6001}
