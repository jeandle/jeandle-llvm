; RUN: opt -passes='require<memoryssa>,jeandle-loop-check-anchor-absorption,verify<memoryssa>' -verify-memoryssa -verify-each -S %s | FileCheck %s
; RUN: opt -passes='jeandle-check-optimization' -verify-each -S %s | FileCheck %s --check-prefix=FULL
; RUN: sed 's/^gate:/gate: call void @effect()/' %s | opt -passes=jeandle-loop-check-anchor-absorption -verify-each -S | FileCheck %s --check-prefix=EFFECT

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare i32 @jeandle.arraylength(ptr addrspace(1)) nounwind willreturn memory(read)
declare void @effect()

; The cold null check is still hoisted, but execution can skip the loop
; without testing the receiver. The failure path retains the entry state.
define i32 @rotated(ptr addrspace(1) noundef %a, i32 noundef %n) {
; CHECK-LABEL: define i32 @rotated(
; CHECK: entry:
; CHECK-NOT: icmp ne ptr
; CHECK: br i1 %enter, label %[[ENTER:[^,]+]], label %exit
; CHECK: [[ENTER]]:
; CHECK: icmp ne ptr addrspace(1) %a, null
; CHECK: br i1 {{.*}}, label %loop, label %anchor.fail
; CHECK: loop:
; CHECK: %i = phi i32 [ 0, %[[ENTER]] ], [ %next, %body ]
; CHECK: br i1 true, label %body, label %fail
; CHECK: anchor.fail:
; CHECK-NEXT: %state = phi i32 [ %n, %[[ENTER]] ]
; CHECK-NEXT: %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -67) [ "deopt"(i32 6, ptr addrspace(1) %a, i32 %state) ]
; FULL-LABEL: define i32 @rotated(
; FULL: entry:
; FULL-NEXT: {{.*}}icmp {{.*}} i32 %n,
; FULL-NEXT: br i1
; FULL: icmp {{eq|ne}} ptr addrspace(1) %a, null
; FULL-NEXT: br i1 {{.*}}!make.implicit
; FULL: @jeandle.arraylength
; EFFECT-LABEL: define i32 @rotated(
; EFFECT: entry:
; EFFECT: br i1 {{.*}}, label %gate, label %anchor.fail
; EFFECT: gate:
; EFFECT-NEXT: call void @effect()
; EFFECT-NEXT: %enter = icmp sgt i32 %n, 0
; EFFECT-NEXT: br i1 %enter, label %loop, label %exit
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %gate, label %anchor.fail, !jeandle.loop.anchor !0
gate:
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %gate ], [ %next, %body ]
  %ok = icmp ne ptr addrspace(1) %a, null, !jeandle.null.check !1
  %wc = call i1 @llvm.experimental.widenable.condition()
  %g = and i1 %ok, %wc
  br i1 %g, label %body, label %fail, !prof !2, !jeandle.null.check !1
body:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %next = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  %result = phi i32 [ 0, %gate ], [ %len, %body ]
  ret i32 %result
anchor.fail:
  %state = phi i32 [ %n, %entry ]
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -67) ["deopt"(i32 6, ptr addrspace(1) %a, i32 %state)]
  ret i32 %ar
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) #0 ["deopt"(i32 12, ptr addrspace(1) %a, i32 %i)]
  ret i32 %r
}

attributes #0 = { "jeandle-implicit-null-check" }
!0 = !{i1 true, i32 4, i32 6}
!1 = !{i32 12}
!2 = !{!"branch_weights", i32 1048575, i32 1}
!java-method-compilation = !{}
