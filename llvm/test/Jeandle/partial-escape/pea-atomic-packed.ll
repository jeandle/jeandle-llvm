; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/pea-atomic-packed.cblog %s | FileCheck %s
; RUN: opt -S -verify-each -passes='partial-escape-iterative' -jeandle-vm-callback-log=%S/Inputs/pea-atomic-packed.cblog %s | FileCheck %s
; RUN: opt -S -passes='require<partial-escape-analysis>' -jeandle-vm-callback-log=%S/Inputs/pea-atomic-packed.cblog %s | FileCheck %s --check-prefix=INPUT

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@instanceOopDesc.base_offset_in_bytes = constant i32 12
@VMOptions.UseCompressedOops = constant i1 true
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare void @sink(ptr addrspace(1))
declare void @safepoint()

; Whole groups use the pre-update witness and update every byte together.

; INPUT-LABEL: @cas_success(
; INPUT: cmpxchg
; CHECK-LABEL: @cas_success(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: cmpxchg
; CHECK: ret i1 true
define i1 @cas_success() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 7, ptr addrspace(1) %p, align 8
  %pair = cmpxchg ptr addrspace(1) %p, i64 7, i64 11 seq_cst seq_cst, align 8
  %old = extractvalue {i64, i1} %pair, 0
  %ok = extractvalue {i64, i1} %pair, 1
  %now = load i64, ptr addrspace(1) %p, align 8
  %a = icmp eq i64 %old, 7
  %b = icmp eq i64 %now, 11
  %both = and i1 %a, %b
  %result = and i1 %both, %ok
  ret i1 %result
}

; INPUT-LABEL: @cas_failure(
; INPUT: cmpxchg
; CHECK-LABEL: @cas_failure(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: cmpxchg
; CHECK: ret i1 true
define i1 @cas_failure() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 7, ptr addrspace(1) %p, align 8
  %pair = cmpxchg ptr addrspace(1) %p, i64 6, i64 11 seq_cst seq_cst, align 8
  %old = extractvalue {i64, i1} %pair, 0
  %ok = extractvalue {i64, i1} %pair, 1
  %now = load i64, ptr addrspace(1) %p, align 8
  %a = icmp eq i64 %old, 7
  %b = icmp eq i64 %now, 7
  %both = and i1 %a, %b
  %failed = xor i1 %ok, true
  %result = and i1 %both, %failed
  ret i1 %result
}

; INPUT-LABEL: @cax_dynamic(
; INPUT: cmpxchg
; CHECK-LABEL: @cax_dynamic(
; CHECK-NOT: @jeandle.new_array
; CHECK: %[[EQ:.*]] = icmp eq i64 %initial, %expected
; CHECK: %[[NEW:.*]] = select i1 %[[EQ]], i64 %update, i64 %initial
; CHECK-NOT: cmpxchg
; CHECK: xor i64 %initial, %[[NEW]]
define i64 @cax_dynamic(i64 %initial, i64 %expected, i64 %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 %initial, ptr addrspace(1) %p, align 8
  %pair = cmpxchg ptr addrspace(1) %p, i64 %expected, i64 %update seq_cst seq_cst, align 8
  %old = extractvalue {i64, i1} %pair, 0
  %now = load i64, ptr addrspace(1) %p, align 8
  %result = xor i64 %old, %now
  ret i64 %result
}

; INPUT-LABEL: @add_wrap(
; INPUT: atomicrmw
; CHECK-LABEL: @add_wrap(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: atomicrmw
; CHECK: ret i1 true
define i1 @add_wrap() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 -1, ptr addrspace(1) %p, align 8
  %old = atomicrmw add ptr addrspace(1) %p, i64 2 seq_cst, align 8
  %now = load i64, ptr addrspace(1) %p, align 8
  %witness = icmp eq i64 %old, -1
  %updated = icmp eq i64 %now, 1
  %result = and i1 %witness, %updated
  ret i1 %result
}

; INPUT-LABEL: @xchg_group(
; INPUT: atomicrmw
; CHECK-LABEL: @xchg_group(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: atomicrmw
; CHECK: ret i1 true
define i1 @xchg_group() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 7, ptr addrspace(1) %p, align 8
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  %now = load i64, ptr addrspace(1) %p, align 8
  %witness = icmp eq i64 %old, 7
  %updated = icmp eq i64 %now, 11
  %result = and i1 %witness, %updated
  ret i1 %result
}

; INPUT-LABEL: @add_default(
; INPUT: atomicrmw
; CHECK-LABEL: @add_default(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: atomicrmw
; CHECK: ret i1 true
define i1 @add_default() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw add ptr addrspace(1) %p, i64 11 seq_cst, align 8
  %now = load i64, ptr addrspace(1) %p, align 8
  %witness = icmp eq i64 %old, 0
  %updated = icmp eq i64 %now, 11
  %result = and i1 %witness, %updated
  ret i1 %result
}

; INPUT-LABEL: @xchg_tail_default(
; INPUT: atomicrmw
; CHECK-LABEL: @xchg_tail_default(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: atomicrmw
; CHECK: ret i1 true
define i1 @xchg_tail_default() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 16, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 24
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  %now = load i64, ptr addrspace(1) %p, align 8
  %witness = icmp eq i64 %old, 0
  %updated = icmp eq i64 %now, 11
  %result = and i1 %witness, %updated
  ret i1 %result
}

; INPUT-LABEL: @cas_default_success(
; INPUT: cmpxchg
; CHECK-LABEL: @cas_default_success(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: cmpxchg
; CHECK: ret i1 true
define i1 @cas_default_success() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %pair = cmpxchg ptr addrspace(1) %p, i64 0, i64 11 seq_cst seq_cst, align 8
  %old = extractvalue {i64, i1} %pair, 0
  %now = load i64, ptr addrspace(1) %p, align 8
  %a = icmp eq i64 %old, 0
  %b = icmp eq i64 %now, 11
  %result = and i1 %a, %b
  ret i1 %result
}

; INPUT-LABEL: @cas_default_failure(
; INPUT: cmpxchg
; CHECK-LABEL: @cas_default_failure(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: cmpxchg
; CHECK: ret i1 true
define i1 @cas_default_failure() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %pair = cmpxchg ptr addrspace(1) %p, i64 1, i64 11 seq_cst seq_cst, align 8
  %old = extractvalue {i64, i1} %pair, 0
  %now = load i64, ptr addrspace(1) %p, align 8
  %a = icmp eq i64 %old, 0
  %b = icmp eq i64 %now, 0
  %result = and i1 %a, %b
  ret i1 %result
}

; INPUT-LABEL: @tail_crossing(
; INPUT: atomicrmw
; CHECK-LABEL: @tail_crossing(
; CHECK: @jeandle.new_array
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @tail_crossing() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 7, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @tail_crossing_second(
; INPUT: atomicrmw
; CHECK-LABEL: @tail_crossing_second(
; CHECK: @jeandle.new_array
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @tail_crossing_second() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 15, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 24
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @header(
; INPUT: atomicrmw
; CHECK-LABEL: @header(
; CHECK: @jeandle.new_array
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @header() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 8
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @unknown_offset(
; INPUT: atomicrmw
; CHECK-LABEL: @unknown_offset(
; CHECK: @jeandle.new_array
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @unknown_offset(i64 %offset) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 %offset
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @under_aligned(
; INPUT: atomicrmw
; CHECK-LABEL: @under_aligned(
; CHECK: @jeandle.new_array
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @under_aligned() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 4
  ret i64 %old
}

; INPUT-LABEL: @misaligned(
; INPUT: atomicrmw
; CHECK-LABEL: @misaligned(
; CHECK: @jeandle.new_array
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @misaligned() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 16, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 20
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @unknown_layout(
; INPUT: atomicrmw
; CHECK-LABEL: @unknown_layout(
; CHECK: @jeandle.new_array
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @unknown_layout() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 99999 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @integer_in_reference_array(
; INPUT: atomicrmw
; CHECK-LABEL: @integer_in_reference_array(
; CHECK: @jeandle.new_array
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @integer_in_reference_array() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @smaller_live_group(
; INPUT: atomicrmw
; CHECK-LABEL: @smaller_live_group(
; CHECK: @jeandle.new_array
; CHECK: store atomic i32 287454020
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @smaller_live_group() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i32 287454020, ptr addrspace(1) %p, align 4
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @same_width_float(
; INPUT: atomicrmw
; CHECK-LABEL: @same_width_float(
; CHECK: @jeandle.new_array
; CHECK: store atomic double %initial
; CHECK: %old = atomicrmw xchg
; CHECK: ret i64 %old
define i64 @same_width_float(double %initial) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store double %initial, ptr addrspace(1) %p, align 8
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 11 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @subgroup_start(
; INPUT: atomicrmw
; CHECK-LABEL: @subgroup_start(
; CHECK: @jeandle.new_array
; CHECK: store atomic i64 %initial
; CHECK: %old = atomicrmw add
; CHECK: ret i32 %old
define i32 @subgroup_start(i64 %initial) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 %initial, ptr addrspace(1) %p, align 8
  %q = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw add ptr addrspace(1) %q, i32 1 seq_cst, align 4
  ret i32 %old
}

; INPUT-LABEL: @subgroup_interior(
; INPUT: atomicrmw
; CHECK-LABEL: @subgroup_interior(
; CHECK: @jeandle.new_array
; CHECK: store atomic i64 %initial
; CHECK: %old = atomicrmw add
; CHECK: ret i32 %old
define i32 @subgroup_interior(i64 %initial) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 %initial, ptr addrspace(1) %p, align 8
  %q = getelementptr i8, ptr addrspace(1) %o, i64 20
  %old = atomicrmw add ptr addrspace(1) %q, i32 1 seq_cst, align 4
  ret i32 %old
}

; INPUT-LABEL: @reference_in_primitive_array(
; INPUT: atomicrmw
; CHECK-LABEL: @reference_in_primitive_array(
; CHECK: @jeandle.new_array
; CHECK: atomicrmw xchg
; CHECK: ret ptr addrspace(1) %old
define ptr addrspace(1) @reference_in_primitive_array() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw xchg ptr addrspace(1) %p, ptr addrspace(1) null seq_cst, align 8
  ret ptr addrspace(1) %old
}

; INPUT-LABEL: @active_replaced_group(
; INPUT: atomicrmw add
; CHECK-LABEL: @active_replaced_group(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: atomicrmw
; CHECK: ret i64 19
define i64 @active_replaced_group(i32 %initial) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 32, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i32 %initial, ptr addrspace(1) %p, align 4
  store i64 9, ptr addrspace(1) %p, align 8
  %old = atomicrmw add ptr addrspace(1) %p, i64 1 seq_cst, align 8
  %now = load i64, ptr addrspace(1) %p, align 8
  %result = add i64 %old, %now
  ret i64 %result
}

!java-method-compilation = !{}
