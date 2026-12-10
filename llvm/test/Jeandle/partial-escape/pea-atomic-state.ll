; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -verify-each -passes='partial-escape-iterative' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -passes='require<partial-escape-analysis>' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=INPUT

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@instanceOopDesc.base_offset_in_bytes = constant i32 12
@VMOptions.UseCompressedOops = constant i1 true

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare void @safepoint()
declare void @sink(ptr addrspace(1))

; A late owner rejection must restore the atomic read's reaching definition,
; even though the conditional update replaced that field entry during analysis.
; INPUT-LABEL: @late_bailout(
; INPUT: cmpxchg
; CHECK-LABEL: @late_bailout(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store i32 7
; CHECK: %pair = cmpxchg
; CHECK: @jeandle.monitorexit_with_lightweight_lock
; CHECK: ret i32 %old
define i32 @late_bailout(ptr addrspace(1) %held, ptr %lock) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23457 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 7, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1) %held, ptr %lock)
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1) %o, ptr %lock)
  ret i32 %old
}

; INPUT-LABEL: @known_loop(
; INPUT: cmpxchg
; CHECK-LABEL: @known_loop(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret i32 11
define i32 @known_loop(i32 %limit) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  store i32 7, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 4
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  %value = load i32, ptr addrspace(1) %p, align 4
  ret i32 %value
}

; Dynamic outcomes become scalar loop-carried field state.
; INPUT-LABEL: @dynamic_loop(
; INPUT: cmpxchg
; CHECK-LABEL: @dynamic_loop(
; CHECK-NOT: @jeandle.new_instance
; CHECK: phi i32
; CHECK: icmp eq i32
; CHECK: select i1
; CHECK-NOT: cmpxchg
; CHECK: ret i32
define i32 @dynamic_loop(i32 %limit, i32 %expected) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %pair = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %i seq_cst seq_cst, align 4
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  %value = load i32, ptr addrspace(1) %p, align 4
  ret i32 %value
}

; A successful nested reference update must reach both the deopt graph and
; the later publication replay; the witness remains the pre-update null.
; INPUT-LABEL: @reference_deopt_publication(
; INPUT: cmpxchg
; CHECK-LABEL: @reference_deopt_publication(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %child = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: call void @safepoint() [ "deopt"(
; CHECK-SAME: i32 42
; CHECK: store atomic i32 42
; CHECK: store atomic ptr addrspace(3)
; CHECK: call void @sink(ptr addrspace(1) %o)
; CHECK: ret i1 true
define i1 @reference_deopt_publication() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %child = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %childp = getelementptr i8, ptr addrspace(1) %child, i64 12
  store i32 42, ptr addrspace(1) %childp, align 4
  %n = addrspacecast ptr addrspace(1) %child to ptr addrspace(3)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) null, ptr addrspace(3) %n seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %pair, 0
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  call void @sink(ptr addrspace(1) %o)
  %isnull = icmp eq ptr addrspace(3) %old, null
  ret i1 %isnull
}


; INPUT-LABEL: @scalar_deopt(
; INPUT: cmpxchg
; CHECK-LABEL: @scalar_deopt(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: %[[EQ:.*]] = icmp eq i32 %initial, %expected
; CHECK: %[[VALUE:.*]] = select i1 %[[EQ]], i32 %update, i32 %initial
; CHECK: call void @safepoint() [ "deopt"(
; CHECK-SAME: i32 %[[VALUE]]
; CHECK: ret i32 %initial
define i32 @scalar_deopt(i32 %initial, i32 %expected, i32 %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 %initial, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %update seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  ret i32 %old
}

; INPUT-LABEL: @derived_expected(
; INPUT: cmpxchg
; CHECK-LABEL: @derived_expected(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %inner = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %derived = getelementptr
; CHECK: store atomic ptr addrspace(1) %inner
; CHECK: cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %derived, ptr addrspace(1) null
; CHECK: ret i1 %ok
define i1 @derived_expected() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %inner = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %derived = getelementptr i8, ptr addrspace(1) %inner, i64 8
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store ptr addrspace(1) %inner, ptr addrspace(1) %p, align 8
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %derived, ptr addrspace(1) null seq_cst seq_cst, align 8
  %ok = extractvalue {ptr addrspace(1), i1} %pair, 1
  ret i1 %ok
}

!java-method-compilation = !{}
