; RUN: opt -passes=jeandle-check-optimization -verify-each -verify-noalias-scope-decl-dom -S %s | FileCheck %s
; RUN: %python %S/Inputs/irce-clone-safety.py opt %s
;
; A loop-local alias declaration must not dominate a copy of itself.
; CHECK-LABEL: define i32 @scopes(
; CHECK: call void @llvm.experimental.noalias.scope.decl
; CHECK: ret i32

declare void @llvm.experimental.noalias.scope.decl(metadata)
define i32 @scopes(i32 noundef %limit, ptr %dst, ptr %src) {
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
preheader:
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %body]
  call void @llvm.experimental.noalias.scope.decl(metadata !2)
  %p = getelementptr i32, ptr %src, i32 %i
  %v = load i32, ptr %p, !alias.scope !2
  %x = mul i32 %i, 1
  %ok = icmp ult i32 %x, 1000
  br i1 %ok, label %body, label %fail, !prof !3
body:
  %q = getelementptr i32, ptr %dst, i32 %i
  store i32 %v, ptr %q, !noalias !2
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %limit
  br i1 %again, label %loop, label %exit, !prof !3
fail:
  ret i32 %v
exit:
  ret i32 %next
empty:
  ret i32 0
}
!0 = distinct !{!0, !"domain"}
!1 = distinct !{!1, !0, !"scope"}
!2 = !{!1}
!3 = !{!"branch_weights", i32 127, i32 1}

; CHECK-LABEL: define i32 @checked(
; CHECK: call void @probe()
; CHECK-NOT: call void @probe()
; CHECK: }

declare void @llvm.assume(i1)
declare void @probe() noduplicate

define i32 @checked(ptr %in, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %len) {
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %loop, label %empty
empty:
  ret i32 -1
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %x = load volatile i32, ptr %in
  %valid = icmp ult i32 %x, 8
  call void @llvm.assume(i1 %valid)
  %ok = icmp ult i32 %i, %len, !jeandle.range.check !5
  br i1 %ok, label %body, label %fail, !jeandle.range.check !5, !prof !4
body:
  call void @probe()
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit, !prof !4
fail:
  ret i32 %i
exit:
  ret i32 %next
}

!java-method-compilation = !{}
!4 = !{!"branch_weights", i32 127, i32 1}
!5 = !{i32 7}
