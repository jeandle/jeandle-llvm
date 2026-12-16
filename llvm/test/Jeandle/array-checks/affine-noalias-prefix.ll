; RUN: opt -S -verify-each -verify-noalias-scope-decl-dom -passes=loop-simplify,lcssa,jeandle-affine-check-versioning %s | FileCheck %s
; RUN: opt -disable-output -verify-each -verify-noalias-scope-decl-dom -passes=loop-simplify,lcssa,jeandle-affine-check-versioning,instcombine,simplifycfg %s

; Both the constrained loop and its checked suffix declare and use their
; own scopes. The same declaration cannot dominate another copy of itself.
; CHECK-LABEL: @test(
; CHECK: call void @llvm.experimental.noalias.scope.decl(metadata ![[MAIN:[0-9]+]])
; CHECK: load i32, {{.*}} !alias.scope ![[MAIN]]
; CHECK: store i32 {{.*}} !noalias ![[MAIN]]
; CHECK: call void @llvm.experimental.noalias.scope.decl(metadata ![[POST:[0-9]+]])
; CHECK: load i32, {{.*}} !alias.scope ![[POST]]
; CHECK: store i32 {{.*}} !noalias ![[POST]]
declare void @llvm.experimental.noalias.scope.decl(metadata)
define i32 @test(i32 noundef %limit, ptr %dst, ptr %src) {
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
  %x = mul i32 %i, 3
  %ok = icmp ult i32 %x, 1000
  br i1 %ok, label %body, label %fail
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
!java-method-compilation = !{}
!0 = distinct !{!0, !"domain"}
!1 = distinct !{!1, !0, !"scope"}
!2 = !{!1}
!3 = !{!"branch_weights", i32 127, i32 1}
