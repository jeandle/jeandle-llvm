; A deopt bundle on an invoke may contain duplicate monitor records.  Removing
; them rebuilds the invoke.  The replacement must go immediately before the old
; invoke; inserting after the block's PHIs would leave a non-terminator at the
; end of the block once the old invoke is erased.  The add below is an ordinary
; instruction between the lock and the invoke so the CHECK-NEXT lines prove the
; rebuilt invoke stays at the original invoke position rather than moving to
; the first insertion point of the block.
;
; RUN: opt -S -passes='lock-coarsening,verify' %s | FileCheck %s

declare void @llvm.lifetime.start.p0(ptr captures(none))
declare void @llvm.lifetime.end.p0(ptr captures(none))
declare i32 @__gxx_personality_v0(...)

declare hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc i32 @exceptional.body()

; CHECK-LABEL: define void @dedup_invoke_deopt(
; CHECK: %lock0 = alloca i64
; CHECK-NOT: %lock1 = alloca
; CHECK: call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK-NOT: call hotspotcc void @jeandle.monitorenter_with_thin_lock
; CHECK: %sum = add i32 %x, 1
; CHECK-NEXT: %value = invoke hotspotcc i32 @exceptional.body() [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock0) ]
; CHECK-NEXT: to label %normal unwind label %unwind
; CHECK: normal:
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK: ret void
; CHECK: unwind:
; CHECK: call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
; CHECK: ret void
define void @dedup_invoke_deopt(ptr addrspace(1) %obj, i32 %x)
    personality ptr @__gxx_personality_v0 {
entry:
  %lock0 = alloca i64
  %lock1 = alloca i64
  call void @llvm.lifetime.start.p0(ptr %lock0)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  store i32 1, ptr addrspace(1) %obj
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock0)
  call void @llvm.lifetime.end.p0(ptr %lock0)

  call void @llvm.lifetime.start.p0(ptr %lock1)
  call hotspotcc void @jeandle.monitorenter_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  %sum = add i32 %x, 1
  %value = invoke hotspotcc i32 @exceptional.body()
      [ "deopt"(i32 99, i32 99, i64 196620, ptr addrspace(1) %obj, ptr %lock1, i64 196620, ptr addrspace(1) %obj, ptr %lock1) ]
      to label %normal unwind label %unwind

normal:
  store i32 %value, ptr addrspace(1) %obj
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call void @llvm.lifetime.end.p0(ptr %lock1)
  ret void

unwind:
  %lp = landingpad i64 cleanup
  call hotspotcc void @jeandle.monitorexit_with_thin_lock(ptr addrspace(1) %obj, ptr %lock1)
  call void @llvm.lifetime.end.p0(ptr %lock1)
  ret void
}
