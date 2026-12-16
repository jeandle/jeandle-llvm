; RUN: opt -passes=jeandle-check-optimization -jeandle-vm-callback-log=%S/Inputs/length-type.cblog -verify-each -S %s | FileCheck %s
; RUN: sed 's/) #0 \[/) [/' %s | opt -passes=jeandle-check-optimization -jeandle-vm-callback-log=%S/Inputs/length-type.cblog -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s --check-prefix=KEEP
;
; The lengths can serve as implicit null checks only with the original
; permissions and proof that each non-null receiver is already an array.
declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare range(i32 0, -2147483648) noundef i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(argmem: read)
declare void @effect(i32, i32, i32)

define i32 @arrays(ptr addrspace(1) noundef "java-klass"="101" %a, ptr addrspace(1) noundef "java-klass"="101" %b, i32 noundef %n) {
; CHECK-LABEL: define i32 @arrays(
; CHECK: %enter = icmp sgt i32 %n, 0
; CHECK-NEXT: br i1 %enter
; CHECK: icmp {{eq|ne}} ptr addrspace(1) %a, null
; CHECK-NEXT: br i1 {{.*}}!make.implicit
; CHECK: @jeandle.arraylength(ptr addrspace(1) {{.*}}%a)
; CHECK: icmp {{eq|ne}} ptr addrspace(1) %b, null
; CHECK-NEXT: br i1 {{.*}}!make.implicit
; CHECK: @jeandle.arraylength(ptr addrspace(1) {{.*}}%b)
; CHECK: @effect
; CHECK: @llvm.experimental.deoptimize.i32(i32 -67)
; KEEP-LABEL: define i32 @arrays(
; KEEP: icmp ne ptr addrspace(1) %a, null
; KEEP: icmp ne ptr addrspace(1) %b, null
; KEEP: and i1
; KEEP: br i1
; KEEP: @effect
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %gate, label %anchor.fail, !jeandle.loop.anchor !0
gate:
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %gate ], [ %next, %body ]
  %na = icmp ne ptr addrspace(1) %a, null
  %wa = call i1 @llvm.experimental.widenable.condition()
  %ca = and i1 %na, %wa
  br i1 %ca, label %first, label %fail, !prof !1
first:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %nb = icmp ne ptr addrspace(1) %b, null
  %wb = call i1 @llvm.experimental.widenable.condition()
  %cb = and i1 %nb, %wb
  br i1 %cb, label %body, label %fail, !prof !1
body:
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) %b)
  call void @effect(i32 %i, i32 %la, i32 %lb)
  %next = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
anchor.fail:
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -67) ["deopt"(i32 6, ptr addrspace(1) %a, ptr addrspace(1) %b, i32 %n)]
  ret i32 %ar
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) #0 ["deopt"(i32 12, ptr addrspace(1) %a, ptr addrspace(1) %b, i32 %i)]
  ret i32 %r
}

attributes #0 = { "jeandle-implicit-null-check" }
!0 = !{i1 true, i32 4, i32 6}
!1 = !{!"branch_weights", i32 1048575, i32 1}
!java-method-compilation = !{}

; A new guard absorbed in a later round does not inherit an earlier
; permission to use a faulting load.
define i32 @mixed_permissions(ptr addrspace(1) noundef "java-klass"="101" %a, ptr addrspace(1) noundef "java-klass"="101" %b, i32 noundef %n) {
; CHECK-LABEL: define i32 @mixed_permissions(
; CHECK-DAG: icmp ne ptr addrspace(1) %a, null
; CHECK-DAG: icmp ne ptr addrspace(1) %b, null
; CHECK: and i1
; CHECK-NEXT: br i1
; CHECK-NOT: !make.implicit
; CHECK: @effect
entry:
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %gate, label %exit
gate:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  %aa = icmp ne ptr addrspace(1) %a, null
  %aw = and i1 %aa, %anchor
  br i1 %aw, label %loop, label %anchor.fail, !jeandle.loop.anchor !0, !make.implicit !2
loop:
  %i = phi i32 [ 0, %gate ], [ %next, %body ]
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %nb = icmp ne ptr addrspace(1) %b, null
  %wb = call i1 @llvm.experimental.widenable.condition()
  %cb = and i1 %nb, %wb
  br i1 %cb, label %body, label %fail, !prof !1
body:
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) %b)
  call void @effect(i32 %i, i32 %la, i32 %lb)
  %next = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
anchor.fail:
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -67) ["deopt"(i32 6, ptr addrspace(1) %a, ptr addrspace(1) %b, i32 %n)]
  ret i32 %ar
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"(i32 12, ptr addrspace(1) %a, ptr addrspace(1) %b, i32 %i)]
  ret i32 %r
}

!2 = !{}
