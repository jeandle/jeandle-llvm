; Folding a nested reentrant region keeps the interpreter-visible recursion
; depth even when one deopt bundle names both acquisitions.  The outer record
; stays real and the inner record becomes an eliminated coarsened record with
; its own BasicLock slot; the VM replays one monitor enter for that slot.

; RUN: opt -S -passes=lock-coarsening %s | FileCheck %s
; RUN: opt -S -passes=lock-coarsening %s | grep -c "call hotspotcc void @jeandle.monitorenter_with_thin_lock" | FileCheck %s --check-prefix=ENTER-COUNT
; RUN: opt -S -passes=lock-coarsening %s | grep -c "call hotspotcc void @jeandle.monitorexit_with_thin_lock" | FileCheck %s --check-prefix=EXIT-COUNT

; ENTER-COUNT: 1
; EXIT-COUNT: 1

declare void @llvm.lifetime.start.p0(ptr captures(none))
declare void @llvm.lifetime.end.p0(ptr captures(none))
declare hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @safepoint_like(ptr) nounwind

; CHECK-LABEL: define void @nested_deopt_same_slot(
; CHECK: %lock0 = alloca i64
; CHECK: %lock1 = alloca i64
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorenter_with_thin_lock
; CHECK: call hotspotcc void @safepoint_like(ptr %lock0) [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0, i64 8590131212, ptr addrspace(1) %obj, ptr %lock1) ]
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorexit_with_thin_lock
define void @nested_deopt_same_slot(ptr addrspace(1) %obj) {
entry:
  %lock0 = alloca i64
  %lock1 = alloca i64
  call void @llvm.lifetime.start.p0(ptr %lock0)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.start.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call hotspotcc void @safepoint_like(ptr %lock0) [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0, i64 196620, ptr addrspace(1) %obj, ptr %lock1) ]
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call void @llvm.lifetime.end.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.end.p0(ptr %lock0)
  ret void
}
