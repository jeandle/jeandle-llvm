; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -verify-each -passes='partial-escape-iterative' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -passes='require<partial-escape-analysis>' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=INPUT

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@instanceOopDesc.base_offset_in_bytes = constant i32 12
@arrayOopDesc.base_offset_in_bytes.int = constant i32 16
@VMOptions.UseCompressedOops = constant i1 true
@arrayOopDesc.element_size.object = constant i32 4
@arrayOopDesc.base_offset_in_bytes.object = constant i32 16

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare void @sink(ptr addrspace(1))

; INPUT-LABEL: @success(
; INPUT: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; INPUT: cmpxchg
; CHECK-LABEL: @success(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret i32 18
define i32 @success() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 7, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  %now = load i32, ptr addrspace(1) %p, align 4
  %sum = add i32 %old, %now
  ret i32 %sum
}

; INPUT-LABEL: @failure(
; INPUT: cmpxchg
; CHECK-LABEL: @failure(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret i32 7
define i32 @failure() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 7, ptr addrspace(1) %p, align 4
  %pair = cmpxchg weak ptr addrspace(1) %p, i32 8, i32 11 acq_rel acquire, align 4
  %ok = extractvalue {i32, i1} %pair, 1
  %now = load i32, ptr addrspace(1) %p, align 4
  %result = select i1 %ok, i32 99, i32 %now
  ret i32 %result
}

; INPUT-LABEL: @symbolic(
; INPUT: cmpxchg
; CHECK-LABEL: @symbolic(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: icmp eq i32
; CHECK: select i1
; CHECK: ret i32
define i32 @symbolic(i32 %initial, i32 %expected, i32 %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 %initial, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %update seq_cst seq_cst, align 4
  %now = load i32, ptr addrspace(1) %p, align 4
  ret i32 %now
}

; INPUT-LABEL: @array_element(
; INPUT: cmpxchg
; CHECK-LABEL: @array_element(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: cmpxchg
; CHECK: ret i32 19
define i32 @array_element() gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 3, i32 28, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 20
  %pair = cmpxchg ptr addrspace(1) %p, i32 0, i32 19 seq_cst seq_cst, align 4
  %now = load i32, ptr addrspace(1) %p, align 4
  ret i32 %now
}

; INPUT-LABEL: @same_virtual_reference(
; INPUT: cmpxchg
; CHECK-LABEL: @same_virtual_reference(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret i1 true
define i1 @same_virtual_reference() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %inner = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %n = addrspacecast ptr addrspace(1) %inner to ptr addrspace(3)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store ptr addrspace(3) %n, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %n, ptr addrspace(3) null seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %pair, 0
  %wide = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
  %eq = icmp eq ptr addrspace(1) %wide, %inner
  ret i1 %eq
}

; INPUT-LABEL: @different_virtual_failure(
; INPUT: cmpxchg
; CHECK-LABEL: @different_virtual_failure(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: ret i1 false
define i1 @different_virtual_failure() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %expected = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store ptr addrspace(1) %o, ptr addrspace(1) %p, align 8
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %expected, ptr addrspace(1) %update seq_cst seq_cst, align 8
  %ok = extractvalue {ptr addrspace(1), i1} %pair, 1
  ret i1 %ok
}

; INPUT-LABEL: @late_publication(
; INPUT: cmpxchg
; CHECK-LABEL: @late_publication(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: store atomic i32 11
; CHECK: call void @sink(ptr addrspace(1) %o)
; CHECK: ret i32 7
define i32 @late_publication() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 7, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  call void @sink(ptr addrspace(1) %o)
  ret i32 %old
}

; INPUT-LABEL: @unknown_offset(
; INPUT: cmpxchg
; CHECK-LABEL: @unknown_offset(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: cmpxchg
; CHECK: ret i1 %ok
define i1 @unknown_offset(i64 %offset) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 %offset
  %pair = cmpxchg ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 4
  %ok = extractvalue {i32, i1} %pair, 1
  ret i1 %ok
}

; INPUT-LABEL: @unaligned(
; INPUT: cmpxchg
; CHECK-LABEL: @unaligned(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: cmpxchg
; CHECK: ret i1 %ok
define i1 @unaligned(i64 %offset) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 13
  %pair = cmpxchg ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 1
  %ok = extractvalue {i32, i1} %pair, 1
  ret i1 %ok
}

; INPUT-LABEL: @mixed_width(
; INPUT: cmpxchg
; CHECK-LABEL: @mixed_width(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store atomic i32 7
; CHECK: cmpxchg
; CHECK: ret i1 %ok
define i1 @mixed_width(i64 %offset) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i32 7, ptr addrspace(1) %p, align 4
  %pair = cmpxchg ptr addrspace(1) %p, i64 7, i64 11 seq_cst seq_cst, align 8
  %ok = extractvalue {i64, i1} %pair, 1
  ret i1 %ok
}

; INPUT-LABEL: @outside_object(
; INPUT: cmpxchg
; CHECK-LABEL: @outside_object(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: cmpxchg
; CHECK: ret i1 %ok
define i1 @outside_object(i64 %offset) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 24
  %pair = cmpxchg ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 4
  %ok = extractvalue {i32, i1} %pair, 1
  ret i1 %ok
}

; INPUT-LABEL: @volatile_access(
; INPUT: cmpxchg
; CHECK-LABEL: @volatile_access(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: cmpxchg volatile
; CHECK: ret i1 %ok
define i1 @volatile_access(i64 %offset) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  %pair = cmpxchg volatile ptr addrspace(1) %p, i32 7, i32 11 seq_cst seq_cst, align 4
  %ok = extractvalue {i32, i1} %pair, 1
  ret i1 %ok
}


; INPUT-LABEL: @reference_array(
; INPUT: cmpxchg
; CHECK-LABEL: @reference_array(
; CHECK-NOT: @jeandle.new_
; CHECK-NOT: cmpxchg
; CHECK: ret i1 true
define i1 @reference_array() gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %n = addrspacecast ptr addrspace(1) %o to ptr addrspace(3)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 20
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) null, ptr addrspace(3) %n seq_cst seq_cst, align 4
  %now = load ptr addrspace(3), ptr addrspace(1) %p, align 4
  %wide = addrspacecast ptr addrspace(3) %now to ptr addrspace(1)
  %eq = icmp eq ptr addrspace(1) %wide, %o
  ret i1 %eq
}

; INPUT-LABEL: @failed_update_survives(
; INPUT: cmpxchg
; CHECK-LABEL: @failed_update_survives(
; CHECK: %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK-NOT: cmpxchg
; CHECK: store atomic i32 42
; CHECK: call void @sink(ptr addrspace(1) %update)
; CHECK: ret i1 false
define i1 @failed_update_survives() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %expected = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %up = getelementptr i8, ptr addrspace(1) %update, i64 12
  store i32 42, ptr addrspace(1) %up, align 4
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %expected, ptr addrspace(1) %update seq_cst seq_cst, align 8
  %ok = extractvalue {ptr addrspace(1), i1} %pair, 1
  call void @sink(ptr addrspace(1) %update)
  ret i1 %ok
}

; INPUT-LABEL: @real_receiver_virtual_operands(
; INPUT: cmpxchg
; CHECK-LABEL: @real_receiver_virtual_operands(
; CHECK: %expected = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store atomic i32 42
; CHECK: cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %expected, ptr addrspace(1) %update seq_cst seq_cst
; CHECK: ret i1 %ok
define i1 @real_receiver_virtual_operands(ptr addrspace(1) %real) gc "hotspotgc" {
  %expected = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %up = getelementptr i8, ptr addrspace(1) %update, i64 12
  store i32 42, ptr addrspace(1) %up, align 4
  %p = getelementptr i8, ptr addrspace(1) %real, i64 16
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %expected, ptr addrspace(1) %update seq_cst seq_cst, align 8
  %ok = extractvalue {ptr addrspace(1), i1} %pair, 1
  ret i1 %ok
}

; INPUT-LABEL: @dynamic_virtual_update(
; INPUT: cmpxchg
; CHECK-LABEL: @dynamic_virtual_update(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: cmpxchg
; CHECK: ret i1 %ok
define i1 @dynamic_virtual_update(ptr addrspace(1) %expected) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %update = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %expected, ptr addrspace(1) %update seq_cst seq_cst, align 8
  %ok = extractvalue {ptr addrspace(1), i1} %pair, 1
  ret i1 %ok
}

; INPUT-LABEL: @aggregate_escape(
; INPUT: cmpxchg
; CHECK-LABEL: @aggregate_escape(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: cmpxchg
; CHECK: ret { i32, i1 } %pair
define {i32, i1} @aggregate_escape() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  %pair = cmpxchg ptr addrspace(1) %p, i32 0, i32 3 seq_cst seq_cst, align 4
  ret {i32, i1} %pair
}

!java-method-compilation = !{}
