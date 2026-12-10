; RUN: opt -S -passes=lock-coarsening %s | FileCheck %s
; RUN: opt -S -passes=lock-coarsening %s | grep -c "call hotspotcc void @jeandle.monitorenter_with_thin_lock" | FileCheck %s --check-prefix=ENTER-COUNT

; Guardrail: an inner BasicLock has a lifetime.end that candidate discovery
; does not erase (it is separated from the inner exit by an opaque call), so
; normalizing the inner slot to the outer one would leave a second, overlapping
; live range on the retained slot.  The slot audit must see that marker and
; reject the candidate instead of letting RegionCalls wave it through.

; ENTER-COUNT: 2

declare void @llvm.lifetime.start.p0(ptr captures(none))
declare void @llvm.lifetime.end.p0(ptr captures(none))
declare hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare void @opaque()

; CHECK-LABEL: define void @stale_lifetime(
; CHECK: %lock0 = alloca i64
; CHECK: %lock1 = alloca i64
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
; CHECK: call void @llvm.lifetime.end.p0(ptr %lock1)
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
define void @stale_lifetime(ptr addrspace(1) %obj) {
entry:
  %lock0 = alloca i64
  %lock1 = alloca i64
  call void @llvm.lifetime.start.p0(ptr %lock0)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.start.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call void @opaque()
  call void @llvm.lifetime.end.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.end.p0(ptr %lock0)
  ret void
}
