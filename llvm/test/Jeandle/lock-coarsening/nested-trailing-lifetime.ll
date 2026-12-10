; RUN: opt -S -passes=lock-coarsening %s | FileCheck %s
; RUN: opt -S -passes=lock-coarsening %s | grep -c "call hotspotcc void @jeandle.monitorenter_with_thin_lock" | FileCheck %s --check-prefix=ENTER-COUNT
; RUN: opt -S -passes=lock-coarsening %s | sed -n '/define void @nested_trailing_lifetime_unanchored/,/^}/p' | grep -c "call hotspotcc void @jeandle.monitorenter_with_thin_lock" | FileCheck %s --check-prefix=STALE-ENTER-COUNT

; The inner slot may have an extra lifetime.end at the end of the enclosing
; function, after the outer lock has already been released.  Inlining commonly
; leaves this marker in the tail block.  Folding it onto the retained slot is
; safe because both live ranges have ended by that point; rejecting it would
; lose the nested optimization after inlining.

; The first function folds to one enter; the second has two enters, because
; its unanchored marker must be kept.  Three is the first count plus the
; declaration of the monitor intrinsic itself.
; ENTER-COUNT: 3
; STALE-ENTER-COUNT: 2

declare void @llvm.lifetime.start.p0(ptr captures(none))
declare void @llvm.lifetime.end.p0(ptr captures(none))
declare void @opaque()
declare hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1), ptr) nounwind

; CHECK-LABEL: define void @nested_trailing_lifetime(
; CHECK: %lock0 = alloca i64
; CHECK-NOT: %lock1 = alloca
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorenter_with_thin_lock
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorexit_with_thin_lock
define void @nested_trailing_lifetime(ptr addrspace(1) %obj) {
entry:
  %lock0 = alloca i64
  %lock1 = alloca i64
  call void @llvm.lifetime.start.p0(ptr %lock0)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.start.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call void @llvm.lifetime.end.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.end.p0(ptr %lock0)
  call void @llvm.lifetime.end.p0(ptr %lock1)
  ret void
}

; A marker separated from the inner exit by an opaque call is not a lifetime
; close owned by that exit.  If it is the only marker for the discarded slot,
; folding it onto the retained slot would leak a live range; keep the
; candidate untouched.

; CHECK-LABEL: define void @nested_trailing_lifetime_unanchored(
; CHECK: %lock0 = alloca i64
; CHECK: %lock1 = alloca i64
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
; CHECK: call void @llvm.lifetime.end.p0(ptr %lock1)
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
define void @nested_trailing_lifetime_unanchored(ptr addrspace(1) %obj) {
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
