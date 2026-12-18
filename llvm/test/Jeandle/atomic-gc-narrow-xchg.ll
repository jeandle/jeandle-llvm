; RUN: opt -passes='default<O3>,expand-narrow-oop-cast,function(lower-atomic-oops),rewrite-statepoints-for-gc,function(jeandle-narrow-oop-marker),verify' -verify-each -S %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare void @safepoint()

; The exchange witness is a narrow root. Its derived slot must also be
; recomputed from the relocated base before the store after the safepoint.
define ptr addrspace(3) @narrow_xchg(ptr addrspace(1) %base, ptr addrspace(3) %value) "use-compressed-oops" gc "hotspotgc" {
; CHECK-LABEL: define ptr addrspace(3) @narrow_xchg(
; CHECK: %slot = getelementptr i8, ptr addrspace(1) %base, i64 24
; CHECK-NEXT: %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) %value acq_rel, align 4
; CHECK-NEXT: [[SP:%.*]] = tail call token {{.*}}@llvm.experimental.gc.statepoint.p0(
; CHECK-SAME: @safepoint,
; CHECK-SAME: "gc-live"(ptr addrspace(3) %old, ptr addrspace(1) %base)
; CHECK-SAME: "deopt"(i64 0, i32 -1, i32 -1, i64 458768, ptr addrspace(3) %old)
; CHECK-NEXT: [[OLD:%.*]] = call coldcc ptr addrspace(3) @llvm.experimental.gc.relocate.p3(token [[SP]], i32 0, i32 0) ; (%old, %old)
; CHECK-NEXT: [[BASE:%.*]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token [[SP]], i32 1, i32 1) ; (%base, %base)
; CHECK-NEXT: [[SLOT:%.*]] = getelementptr i8, ptr addrspace(1) [[BASE]], i64 24
; CHECK-NEXT: store atomic i32 5, ptr addrspace(1) [[SLOT]] unordered, align 4
; CHECK-NEXT: ret ptr addrspace(3) [[OLD]]
entry:
  %slot = getelementptr i8, ptr addrspace(1) %base, i64 24
  %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) %value acq_rel, align 4
  call void @safepoint()
  store atomic i32 5, ptr addrspace(1) %slot unordered, align 4
  ret ptr addrspace(3) %old
}
