; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" %s | FileCheck %s

; A monitorenter describes the state at its bytecode in a deopt bundle: the
; receiver is a local and the monitor is held. The bundle is frame state, not
; an escape. It does not keep a virtual receiver alive, and it does not stop
; PEA from eliding a balanced pair.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1), ptr) nounwind "jeandle.not-guaranteed-safepoint"
declare hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare void @sink(ptr addrspace(1))
declare i32 @__gxx_personality_v0(...)

define void @escape_with_lock_held() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %lk = alloca i64, align 8
  %OrigPcSlot = alloca i64, align 8
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
            ptr inttoptr (i64 12345 to ptr), i32 16, i1 false)
       to label %n unwind label %u
n:
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(
              ptr addrspace(1) %o, ptr %lk)
       [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %o,
                 i64 196620, ptr addrspace(1) %o, ptr %lk,
                 i64 327695, ptr %OrigPcSlot) ]
  call void @sink(ptr addrspace(1) %o)
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(
              ptr addrspace(1) %o, ptr %lk)
  ret void
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; The receiver escapes with the lock held: the pair stays, taken on the real
; object. PEA re-emits the enter at the materialization point, without the
; bundle of the removed call.
; CHECK-LABEL: define void @escape_with_lock_held
; CHECK: invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
; CHECK: call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1) %o, ptr %lk){{$}}
; CHECK-NEXT: call void @sink(ptr addrspace(1) %o)
; CHECK: call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1) %o, ptr %lk)

define void @elided_pair_drops_bundle() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %lk = alloca i64, align 8
  %OrigPcSlot = alloca i64, align 8
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
            ptr inttoptr (i64 12345 to ptr), i32 16, i1 false)
       to label %n unwind label %u
n:
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(
              ptr addrspace(1) %o, ptr %lk)
       [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %o,
                 i64 196620, ptr addrspace(1) %o, ptr %lk,
                 i64 327695, ptr %OrigPcSlot) ]
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(
              ptr addrspace(1) %o, ptr %lk)
  ret void
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define void @elided_pair_drops_bundle
; CHECK-NOT: jeandle.new_instance
; CHECK-NOT: monitorenter
; CHECK-NOT: monitorexit
; CHECK-NOT: "deopt"
; CHECK: ret void

!java-method-compilation = !{}
