; RUN: opt -S -verify-each \
; RUN:   -passes="loop-simplify,require<partial-escape-analysis>,partial-escape-transform" \
; RUN:   %s | FileCheck %s

; Loop-header and latch Case C merges form a cyclic synthetic-source graph.
; The equality replacement is later dropped when %guard is rejected by the
; unmatched monitorexit, so the final deopt audit must walk through %next.object.  The
; walk must terminate on a visited ObjectID set, find both ordinary loop
; allocation leaves, and retry with those sites retained as real objects.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
@held_monitor = external global ptr addrspace(1)
declare hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare void @safepoint()
declare i32 @__gxx_personality_v0(...)

define void @cyclic_synthetic_deopt_audit(i32 %n)
    gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %guard = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
      ptr inttoptr (i64 7777 to ptr), i32 16, i1 false)
      to label %alloc.initial unwind label %unwind

alloc.initial:
  %initial = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
      ptr inttoptr (i64 7777 to ptr), i32 16, i1 false)
      to label %preheader unwind label %unwind

preheader:
  br label %loop

loop:
  %i = phi i32 [ 0, %preheader ], [ %next.i, %latch ]
  %carried = phi ptr addrspace(1)
      [ %initial, %preheader ], [ %next.object, %latch ]
  %replace = icmp eq i32 %i, 3
  br i1 %replace, label %allocate.replacement, label %keep

allocate.replacement:
  %replacement = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
      ptr inttoptr (i64 7777 to ptr), i32 16, i1 false)
      to label %replacement.normal unwind label %unwind

replacement.normal:
  br label %latch

keep:
  br label %latch

latch:
  %next.object = phi ptr addrspace(1)
      [ %replacement, %replacement.normal ], [ %carried, %keep ]
  %next.i = add i32 %i, 1
  %continue = icmp slt i32 %next.i, %n
  br i1 %continue, label %loop, label %exit

exit:
  %same = icmp eq ptr addrspace(1) %guard, %next.object
  call void @safepoint()
      [ "deopt"(i32 99, i32 99, i64 10, i1 %same) ]
  %lock = alloca i64, align 8
  %held = load ptr addrspace(1), ptr @held_monitor
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1) %held, ptr %lock)
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1) %guard, ptr %lock)
  ret void

unwind:
  %ex = landingpad i64 cleanup
  resume i64 %ex
}

; CHECK-LABEL: define void @cyclic_synthetic_deopt_audit(
; CHECK-COUNT-3: invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %same = icmp eq ptr addrspace(1) %guard, %next.object
; CHECK: call void @safepoint()
; CHECK-SAME: i1 %same
; CHECK: call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(
; CHECK-NOT: poison

!java-method-compilation = !{}
