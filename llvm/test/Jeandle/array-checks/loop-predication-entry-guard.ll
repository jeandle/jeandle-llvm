; RUN: opt -passes='jeandle-check-optimization' -jeandle-vm-callback-log=%S/Inputs/length-type.cblog -verify-each -S %s | FileCheck %s

; A Java signed positive entry bound is enough to recover the ordered latch
; after LFTR. The bound has no unsigned range outside that control edge.
declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare range(i32 0, -2147483648) noundef i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(argmem: read)
declare void @effect(i32)

define i32 @signed_entry(ptr addrspace(1) noundef "java-klass"="101" %a, i32 noundef %n) {
; CHECK-LABEL: define i32 @signed_entry(
; CHECK-NOT: @llvm.umin
; CHECK-NOT: postloop
; CHECK: loop:
; CHECK-NOT: br i1
; CHECK: call void @effect
; CHECK-NOT: br i1
; CHECK: br i1 {{.*}}, label %{{.*}}, label %{{.*}}
; CHECK-NOT: postloop
; CHECK-NOT: call i1 @jeandle.loop.anchor.condition
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %test, label %anchor.fail, !jeandle.loop.anchor !0
test:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [0, %test], [%next, %body]
  %nonnull = icmp ne ptr addrspace(1) %a, null
  %wc = call i1 @llvm.experimental.widenable.condition()
  %check = and i1 %nonnull, %wc
  br i1 %check, label %range, label %null.fail, !prof !1
range:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %inbounds = icmp ult i32 %i, %length
  %wc.range = call i1 @llvm.experimental.widenable.condition()
  %check.range = and i1 %inbounds, %wc.range
  br i1 %check.range, label %body, label %range.fail, !prof !1
body:
  call void @effect(i32 %i)
  %next = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !2
exit:
  ret i32 0
anchor.fail:
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -67) ["deopt"(ptr addrspace(1) %a, i32 %n, i32 0)]
  ret i32 %ar
null.fail:
  %nr = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"(ptr addrspace(1) %a, i32 %n, i32 %i)]
  ret i32 %nr
range.fail:
  %rr = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %a, i32 %n, i32 %i)]
  ret i32 %rr
}
!0 = !{i1 true, i32 4, i32 6}
!1 = !{!"branch_weights", i32 1048575, i32 1}
!2 = !{!"branch_weights", i32 1, i32 127}
!java-method-compilation = !{}
define i32 @signed_start(ptr addrspace(1) noundef "java-klass"="101" %a, i32 noundef %start, i32 noundef %n) {
; CHECK-LABEL: define i32 @signed_start(
; CHECK-NOT: @llvm.umin
; CHECK-NOT: postloop
; CHECK-NOT: affine.slow
; CHECK: loop:
; CHECK-NOT: br i1
; CHECK: call void @effect
; CHECK-NOT: br i1
; CHECK: br i1 {{.*}}, label %{{.*}}, label %{{.*}}
; CHECK-NOT: postloop
; CHECK-NOT: affine.slow
; CHECK-NOT: call i1 @jeandle.loop.anchor.condition
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %test, label %anchor.fail, !jeandle.loop.anchor !0
test:
  %positive = icmp sgt i32 %n, %start
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [%start, %test], [%next, %body]
  %nonnull = icmp ne ptr addrspace(1) %a, null
  %wc = call i1 @llvm.experimental.widenable.condition()
  %check = and i1 %nonnull, %wc
  br i1 %check, label %range, label %null.fail, !prof !1
range:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %inbounds = icmp ult i32 %i, %length
  %wc.range = call i1 @llvm.experimental.widenable.condition()
  %check.range = and i1 %inbounds, %wc.range
  br i1 %check.range, label %body, label %range.fail, !prof !1
body:
  call void @effect(i32 %i)
  %next = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %exit, label %loop, !prof !2
exit:
  ret i32 0
anchor.fail:
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -67) ["deopt"(ptr addrspace(1) %a, i32 %n, i32 %start)]
  ret i32 %ar
null.fail:
  %nr = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"(ptr addrspace(1) %a, i32 %n, i32 %i)]
  ret i32 %nr
range.fail:
  %rr = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %a, i32 %n, i32 %i)]
  ret i32 %rr
}
