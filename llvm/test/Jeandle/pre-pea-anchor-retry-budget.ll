; RUN: opt -passes='pre-pea-full-unroll' -pass-remarks-missed=pre-pea-allocation-unroll-hints -verify-each -S %s 2>&1 | FileCheck %s

target triple = "aarch64-unknown-linux-gnu"
declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i32 @llvm.experimental.deoptimize.i32(...)


declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare void @jeandle.safepoint_poll() nounwind willreturn

; The marker outside both loops enables a retry. After the inner pair
; unrolls, copying two poll states 71 times exceeds the state budget.
define ptr addrspace(1) @array_retry() {
; CHECK: remark: {{.*}}full-unroll exceeds IR or deopt-state budget
; CHECK-LABEL: define ptr addrspace(1) @array_retry(
; CHECK: %o = phi i32
; CHECK-NOT: %i = phi
; CHECK: call void @jeandle.safepoint_poll()
; CHECK: call void @jeandle.safepoint_poll()
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: ret ptr addrspace(1) %arr
entry:
  %arr = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr null, i32 72, i32 304, i32 16, i32 1048576, i1 false, i1 false)
  %marker = call i1 @jeandle.loop.anchor.condition()
  br i1 %marker, label %pre, label %fail, !jeandle.loop.anchor !0
pre:
  br label %outer
outer:
  %o = phi i32 [0, %pre], [%onext, %outer.latch]
  %addr = getelementptr i32, ptr addrspace(1) %arr, i32 %o
  br label %inner
inner:
  %i = phi i32 [0, %outer], [%inext, %inner]
  store volatile i32 %i, ptr addrspace(1) %addr
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i, i32 %o, i32 %i) ]
  %inext = add nuw nsw i32 %i, 1
  %again = icmp ult i32 %inext, 2
  br i1 %again, label %inner, label %outer.latch
outer.latch:
  %onext = add nuw nsw i32 %o, 1
  %more = icmp ult i32 %onext, 72
  br i1 %more, label %outer, label %exit
exit:
  ret ptr addrspace(1) %arr
fail:
  unreachable
}
!0 = !{i1 true, i32 4, i32 4}
