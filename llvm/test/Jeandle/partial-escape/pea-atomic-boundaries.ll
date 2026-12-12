; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -verify-each -passes='partial-escape-iterative' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@instanceOopDesc.base_offset_in_bytes = constant i32 12
@VMOptions.UseCompressedOops = constant i1 true
declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare void @sink(ptr addrspace(1))
declare void @safepoint()

; CHECK-LABEL: @narrow_i8(
; CHECK-NOT: cmpxchg
; CHECK-NOT: @jeandle.new_instance
; CHECK: ret i8 4
define i8 @narrow_i8() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i8 -7, ptr addrspace(1) %p, align 1
  %pair = cmpxchg ptr addrspace(1) %p, i8 -7, i8 11 seq_cst seq_cst, align 1
  %old = extractvalue {i8, i1} %pair, 0
  %now = load i8, ptr addrspace(1) %p, align 1
  %sum = add i8 %old, %now
  ret i8 %sum
}

; CHECK-LABEL: @narrow_i16(
; CHECK-NOT: cmpxchg
; CHECK-NOT: @jeandle.new_instance
; CHECK: ret i16 0
define i16 @narrow_i16() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i16 -30000, ptr addrspace(1) %p, align 2
  %pair = cmpxchg ptr addrspace(1) %p, i16 -30000, i16 30000 seq_cst seq_cst, align 2
  %old = extractvalue {i16, i1} %pair, 0
  %now = load i16, ptr addrspace(1) %p, align 2
  %sum = add i16 %old, %now
  ret i16 %sum
}

; Strengthening weak CAS is a permitted refinement.
; CHECK-LABEL: @weak_success(
; CHECK-NOT: cmpxchg
; CHECK: ret i32 18
define i32 @weak_success() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i32 7, ptr addrspace(1) %p, align 4
  %pair = cmpxchg weak ptr addrspace(1) %p, i32 7, i32 11 acq_rel acquire, align 4
  %old = extractvalue {i32, i1} %pair, 0
  %now = load i32, ptr addrspace(1) %p, align 4
  %sum = add i32 %old, %now
  ret i32 %sum
}

; CHECK-LABEL: @partial_overlap(
; CHECK: @jeandle.new_instance
; CHECK: store atomic i32 287454020
; CHECK: cmpxchg {{.*}} i8 51, i8 7
; CHECK: ret i1 %ok
define i1 @partial_overlap() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %q = getelementptr i8, ptr addrspace(1) %o, i64 17
  store i32 287454020, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %q, i8 51, i8 7 seq_cst seq_cst, align 1
  %ok = extractvalue {i8, i1} %pair, 1
  ret i1 %ok
}

; A witness survives after its old target is materialized on one branch.
; CHECK-LABEL: @branch_witness(
; CHECK-NOT: cmpxchg
; CHECK: ret ptr addrspace(1)
define ptr addrspace(1) @branch_witness(i1 %take) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %inner = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store ptr addrspace(1) %inner, ptr addrspace(1) %p, align 8
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %inner, ptr addrspace(1) null seq_cst seq_cst, align 8
  br i1 %take, label %escape, label %skip
escape:
  call void @sink(ptr addrspace(1) %inner)
  br label %join
skip:
  br label %join
join:
  %old = extractvalue {ptr addrspace(1), i1} %pair, 0
  ret ptr addrspace(1) %old
}

; A late rejection has to discard scalar aliases propagated to another VO.
; CHECK-LABEL: @late_bailout_cross_owner(
; CHECK: store i32 7
; CHECK: cmpxchg
; CHECK: @jeandle.monitorexit_with_lightweight_lock
; CHECK: ret i32
define i32 @late_bailout_cross_owner(ptr addrspace(1) %held, ptr %lock) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23457 to ptr), i32 24, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  store i32 7, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  store i32 %old, ptr addrspace(1) %q, align 4
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1) %held, ptr %lock)
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1) %o, ptr %lock)
  %value = load i32, ptr addrspace(1) %q, align 4
  ret i32 %value
}

!java-method-compilation = !{}
