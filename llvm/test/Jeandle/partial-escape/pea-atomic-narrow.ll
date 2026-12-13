; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -verify-each -passes='partial-escape-iterative' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -passes='require<partial-escape-analysis>' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=INPUT --implicit-check-not=pea.semantic.oop
; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=DEFERRED

; Raw narrow loads are the representation left when InstCombine cancels the
; frontend's decode/encode pair. Equality of one captured load must survive
; the semantic widening performed by an earlier virtual field store.
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@instanceOopDesc.base_offset_in_bytes = constant i32 12
@VMOptions.UseCompressedOops = constant i1 true
@arrayOopDesc.element_size.object = constant i32 4
@arrayOopDesc.base_offset_in_bytes.object = constant i32 16

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare void @sink(ptr addrspace(1))
declare void @safepoint()

; INPUT-LABEL: @captured_narrow(
; INPUT: %initial = load atomic ptr addrspace(3)
; INPUT: cmpxchg {{.*}} ptr addrspace(3) %initial, ptr addrspace(3) %update
; CHECK-LABEL: @captured_narrow(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret i1 true
define i1 @captured_narrow(ptr addrspace(1) %source) gc "hotspotgc" {
  %initial = load atomic ptr addrspace(3), ptr addrspace(1) %source unordered, align 4
  %nextp = getelementptr i8, ptr addrspace(1) %source, i64 4
  %update = load atomic ptr addrspace(3), ptr addrspace(1) %nextp unordered, align 4
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store ptr addrspace(3) %initial, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %initial, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %pair, 0
  %now = load ptr addrspace(3), ptr addrspace(1) %p, align 4
  %oldok = icmp eq ptr addrspace(3) %old, %initial
  %newok = icmp eq ptr addrspace(3) %now, %update
  %ok = and i1 %oldok, %newok
  ret i1 %ok
}

; INPUT-LABEL: @distinct_narrow_loads(
; INPUT: %initial = load atomic ptr addrspace(3)
; INPUT: %expected = load atomic ptr addrspace(3)
; INPUT: cmpxchg
; CHECK-LABEL: @distinct_narrow_loads(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: icmp eq ptr addrspace({{[13]}})
; CHECK: select i1
; CHECK: ret ptr addrspace(3)
define ptr addrspace(3) @distinct_narrow_loads(ptr addrspace(1) %source, ptr addrspace(3) %update) gc "hotspotgc" {
  %initial = load atomic ptr addrspace(3), ptr addrspace(1) %source unordered, align 4
  %expectedp = getelementptr i8, ptr addrspace(1) %source, i64 4
  %expected = load atomic ptr addrspace(3), ptr addrspace(1) %expectedp unordered, align 4
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store ptr addrspace(3) %initial, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %expected, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %now = load ptr addrspace(3), ptr addrspace(1) %p, align 4
  ret ptr addrspace(3) %now
}

; INPUT-LABEL: @null_to_narrow_array(
; INPUT: cmpxchg
; CHECK-LABEL: @null_to_narrow_array(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: cmpxchg
; CHECK: ret ptr addrspace(3) %update
define ptr addrspace(3) @null_to_narrow_array(ptr addrspace(3) %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 20
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) null, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %now = load ptr addrspace(3), ptr addrspace(1) %p, align 4
  ret ptr addrspace(3) %now
}

; INPUT-LABEL: @narrow_to_null(
; INPUT: cmpxchg
; CHECK-LABEL: @narrow_to_null(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret ptr addrspace(3) null
define ptr addrspace(3) @narrow_to_null(ptr addrspace(3) %initial) gc "hotspotgc" {
  %wide = addrspacecast ptr addrspace(3) %initial to ptr addrspace(1)
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  %encoded = addrspacecast ptr addrspace(1) %wide to ptr addrspace(3)
  store ptr addrspace(3) %encoded, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %initial, ptr addrspace(3) null seq_cst seq_cst, align 4
  %now = load ptr addrspace(3), ptr addrspace(1) %p, align 4
  ret ptr addrspace(3) %now
}

; Known failure neither consumes nor widens a dead raw update operand.
; INPUT-LABEL: @dead_narrow_update(
; INPUT: cmpxchg
; CHECK-LABEL: @dead_narrow_update(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: addrspacecast
; CHECK-NOT: cmpxchg
; CHECK: ret i1 false
; DEFERRED-LABEL: @dead_narrow_update(
; DEFERRED-NOT: addrspacecast
; DEFERRED-NOT: cmpxchg
; DEFERRED: ret i1 false
define i1 @dead_narrow_update(ptr addrspace(3) %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %encoded = addrspacecast ptr addrspace(1) %o to ptr addrspace(3)
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %encoded, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %ok = extractvalue {ptr addrspace(3), i1} %pair, 1
  ret i1 %ok
}

; A dynamic private loop uses an AS1 field PHI and stable semantic casts for
; its narrow operands. The accepted fold is already valid before cleanup.
; Iterative cleanup can discard the unused scalar field recurrence entirely.
; INPUT-LABEL: @unknown_narrow_loop(
; INPUT: cmpxchg
; CHECK-LABEL: @unknown_narrow_loop(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret void
; DEFERRED-LABEL: @unknown_narrow_loop(
; DEFERRED-NOT: @jeandle.new_instance
; DEFERRED: %[[DFIELD:.*]] = phi ptr addrspace(1)
; DEFERRED: %[[DUPDATE:.*]] = addrspacecast ptr addrspace(3) %update to ptr addrspace(1)
; DEFERRED: %[[DEXPECTED:.*]] = addrspacecast ptr addrspace(3) %expected to ptr addrspace(1)
; DEFERRED: %[[DEQUAL:.*]] = icmp eq ptr addrspace(1) %[[DFIELD]], %[[DEXPECTED]]
; DEFERRED: select i1 %[[DEQUAL]], ptr addrspace(1) %[[DUPDATE]], ptr addrspace(1) %[[DFIELD]]
; DEFERRED-NOT: cmpxchg
; DEFERRED: ret void
define void @unknown_narrow_loop(ptr addrspace(3) %expected, ptr addrspace(3) %update, i32 %limit) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %expected, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

; INPUT-LABEL: @captured_narrow_loop(
; INPUT: cmpxchg
; CHECK-LABEL: @captured_narrow_loop(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret ptr addrspace(3) %update
; DEFERRED-LABEL: @captured_narrow_loop(
; DEFERRED-NOT: @jeandle.new_instance
; DEFERRED: %[[CAPTURED:.*]] = addrspacecast ptr addrspace(3) %update to ptr addrspace(1)
; DEFERRED-NOT: cmpxchg
; DEFERRED: %[[NARROW:.*]] = addrspacecast ptr addrspace(1) %[[CAPTURED]] to ptr addrspace(3)
; DEFERRED: ret ptr addrspace(3) %[[NARROW]]
define ptr addrspace(3) @captured_narrow_loop(ptr addrspace(3) %initial, ptr addrspace(3) %update, i32 %limit) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  store ptr addrspace(3) %initial, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %initial, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  %now = load ptr addrspace(3), ptr addrspace(1) %p, align 4
  ret ptr addrspace(3) %now
}

; Scalar reference state is semantic AS1 in deopt and physical AS3 on replay.
; INPUT-LABEL: @narrow_replay(
; INPUT: cmpxchg
; CHECK-LABEL: @narrow_replay(
; CHECK: @jeandle.new_array
; CHECK-NOT: cmpxchg
; CHECK: call void @safepoint() [ "deopt"(
; CHECK-SAME: ptr addrspace(1)
; CHECK: store atomic ptr addrspace(3) %update
; CHECK: call void @sink(ptr addrspace(1) %o)
; CHECK: ret void
define void @narrow_replay(ptr addrspace(3) %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 20
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) null, ptr addrspace(3) %update seq_cst seq_cst, align 4
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  call void @sink(ptr addrspace(1) %o)
  ret void
}

; INPUT-LABEL: @narrow_late_bailout(
; INPUT: cmpxchg
; CHECK-LABEL: @narrow_late_bailout(
; CHECK: @jeandle.new_instance
; CHECK: store ptr addrspace(3) %initial
; CHECK: cmpxchg
; CHECK: @jeandle.monitorexit_with_lightweight_lock
; CHECK: ret ptr addrspace(3) %old
; DEFERRED-LABEL: @narrow_late_bailout(
; DEFERRED-NOT: addrspacecast
; DEFERRED: cmpxchg
; DEFERRED-NOT: addrspacecast
; DEFERRED: ret ptr addrspace(3) %old
define ptr addrspace(3) @narrow_late_bailout(ptr addrspace(3) %initial, ptr addrspace(3) %update, ptr addrspace(1) %held, ptr %lock) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23457 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store ptr addrspace(3) %initial, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %initial, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %pair, 0
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1) %held, ptr %lock)
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1) %o, ptr %lock)
  ret ptr addrspace(3) %old
}


; INPUT-LABEL: @narrow_instance_replay(
; INPUT: cmpxchg
; CHECK-LABEL: @narrow_instance_replay(
; CHECK: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: call void @safepoint() [ "deopt"(
; CHECK-SAME: ptr addrspace(1)
; CHECK: store atomic ptr addrspace(3) %update
; CHECK: call void @sink(ptr addrspace(1) %o)
; CHECK: ret ptr addrspace(3) %initial
define ptr addrspace(3) @narrow_instance_replay(ptr addrspace(3) %initial, ptr addrspace(3) %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store ptr addrspace(3) %initial, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %initial, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %pair, 0
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  call void @sink(ptr addrspace(1) %o)
  ret ptr addrspace(3) %old
}


; INPUT-LABEL: @narrow_virtual_update_fallback(
; INPUT: cmpxchg
; CHECK-LABEL: @narrow_virtual_update_fallback(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: cmpxchg {{.*}} ptr addrspace(3) %expected, ptr addrspace(3) %encoded
; CHECK: ret i1 %ok
; DEFERRED-LABEL: @narrow_virtual_update_fallback(
; DEFERRED-NOT: addrspacecast ptr addrspace(3) %expected
; DEFERRED: cmpxchg
; DEFERRED-NOT: addrspacecast ptr addrspace(3) %expected
; DEFERRED: ret i1 %ok
define i1 @narrow_virtual_update_fallback(ptr addrspace(3) %expected) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %encoded = addrspacecast ptr addrspace(1) %update to ptr addrspace(3)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %expected, ptr addrspace(3) %encoded seq_cst seq_cst, align 4
  %ok = extractvalue {ptr addrspace(3), i1} %pair, 1
  ret i1 %ok
}

!java-method-compilation = !{}
