; RUN: opt -passes='function(lower-atomic-oops),rewrite-statepoints-for-gc,verify' -S %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare void @safepoint()

define ptr addrspace(1) @wide(ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %value) gc "hotspotgc" {
; CHECK-LABEL: define ptr addrspace(1) @wide(
; CHECK: ptrtoint ptr addrspace(1) %expected to i64
; CHECK: ptrtoint ptr addrspace(1) %value to i64
; CHECK: cmpxchg weak ptr addrspace(1) %slot, i64 {{.*}} release monotonic, align 8
; CHECK: [[BITS:%.*]] = extractvalue { i64, i1 } {{.*}}, 0
; CHECK-NEXT: [[OLD:%.*]] = inttoptr i64 [[BITS]] to ptr addrspace(1)
; CHECK: gc.statepoint
; CHECK: gc.relocate{{.*}} ; ({{.*}}, {{.*}})
; CHECK: ret ptr addrspace(1)
  %pair = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %value release monotonic, align 8
  %old = extractvalue { ptr addrspace(1), i1 } %pair, 0
  %ok = extractvalue { ptr addrspace(1), i1 } %pair, 1
  call void @safepoint()
  %result = select i1 %ok, ptr addrspace(1) %old, ptr addrspace(1) %value
  ret ptr addrspace(1) %result
}

define ptr addrspace(3) @narrow(ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %value) gc "hotspotgc" {
; CHECK-LABEL: define ptr addrspace(3) @narrow(
; CHECK: cmpxchg volatile ptr addrspace(1) %slot, i32 {{.*}} seq_cst seq_cst, align 4
; CHECK: [[BITS:%.*]] = extractvalue { i32, i1 } {{.*}}, 0
; CHECK-NEXT: [[OLD:%.*]] = inttoptr i32 [[BITS]] to ptr addrspace(3)
; CHECK: gc.statepoint
; CHECK: gc.relocate.p3
; CHECK: ret ptr addrspace(3)
  %pair = cmpxchg volatile ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %value seq_cst seq_cst, align 4
  %old = extractvalue { ptr addrspace(3), i1 } %pair, 0
  call void @safepoint()
  ret ptr addrspace(3) %old
}

define i1 @primitive(ptr %slot) gc "hotspotgc" {
; CHECK-LABEL: define i1 @primitive(
; CHECK: cmpxchg ptr %slot, i32 1, i32 2 acquire acquire, align 4
; CHECK-NOT: ptrtoint
; CHECK: ret i1
  %pair = cmpxchg ptr %slot, i32 1, i32 2 acquire acquire, align 4
  %ok = extractvalue { i32, i1 } %pair, 1
  ret i1 %ok
}
