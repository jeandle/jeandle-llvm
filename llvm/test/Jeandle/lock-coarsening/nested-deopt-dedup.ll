; Repeated monitor records for one BasicLock describe the same acquisition seen
; through several inline scopes.  Coarsening must keep exactly one record per
; slot instead of letting the VM replay one acquisition twice.  The three
; functions cover: duplicates on the anchor slot, a mixed bundle with a
; repeated anchor plus a distinct singleton, and duplicates on a discarded
; slot that becomes an index=2 replay record.

; RUN: opt -S -passes=lock-coarsening %s | FileCheck %s

declare void @llvm.lifetime.start.p0(ptr captures(none))
declare void @llvm.lifetime.end.p0(ptr captures(none))
declare hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @safepoint_like(ptr) nounwind

; The anchor slot is repeated and there is no second acquisition.  The inner
; BasicLock disappears completely with its duplicate monitor record.
; CHECK-LABEL: define void @dedup_all_same_slot(
; CHECK: %lock0 = alloca i64
; CHECK-NOT: %lock1 = alloca
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorenter_with_thin_lock
; CHECK: call hotspotcc void @safepoint_like(ptr %lock0) [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0) ]
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorexit_with_thin_lock
define void @dedup_all_same_slot(ptr addrspace(1) %obj) {
entry:
  %lock0 = alloca i64
  %lock1 = alloca i64
  call void @llvm.lifetime.start.p0(ptr %lock0)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.start.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call hotspotcc void @safepoint_like(ptr %lock1) [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0, i64 196620, ptr addrspace(1) %obj, ptr %lock0) ]
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call void @llvm.lifetime.end.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.end.p0(ptr %lock0)
  ret void
}

; The anchor is duplicated while a second acquisition remains.  One anchor
; record survives, the anchor duplicate is deleted, and the singleton on lock1
; becomes the retained object's recursive index=2 record on its own slot.
; CHECK-LABEL: define void @dedup_mixed_anchor_and_singleton(
; CHECK: %lock0 = alloca i64
; CHECK: %lock1 = alloca i64
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorenter_with_thin_lock
; CHECK: call hotspotcc void @safepoint_like(ptr %lock0) [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0, i64 8590131212, ptr addrspace(1) %obj, ptr %lock1) ]
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorexit_with_thin_lock
define void @dedup_mixed_anchor_and_singleton(ptr addrspace(1) %obj) {
entry:
  %lock0 = alloca i64
  %lock1 = alloca i64
  call void @llvm.lifetime.start.p0(ptr %lock0)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.start.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call hotspotcc void @safepoint_like(ptr %lock1) [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0, i64 196620, ptr addrspace(1) %obj, ptr %lock0, i64 196620, ptr addrspace(1) %obj, ptr %lock1) ]
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call void @llvm.lifetime.end.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.end.p0(ptr %lock0)
  ret void
}

; The discarded slot is repeated.  Exactly one index=2 record survives and
; keeps lock1 as its BasicLock, while the outer anchor remains real on lock0.
; CHECK-LABEL: define void @dedup_discarded_slot(
; CHECK: %lock0 = alloca i64
; CHECK: %lock1 = alloca i64
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorenter_with_thin_lock
; CHECK: call hotspotcc void @safepoint_like(ptr %lock0) [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0, i64 8590131212, ptr addrspace(1) %obj, ptr %lock1) ]
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorexit_with_thin_lock
define void @dedup_discarded_slot(ptr addrspace(1) %obj) {
entry:
  %lock0 = alloca i64
  %lock1 = alloca i64
  call void @llvm.lifetime.start.p0(ptr %lock0)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.start.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call hotspotcc void @safepoint_like(ptr %lock1) [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0, i64 196620, ptr addrspace(1) %obj, ptr %lock1, i64 196620, ptr addrspace(1) %obj, ptr %lock1) ]
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call void @llvm.lifetime.end.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.end.p0(ptr %lock0)
  ret void
}
