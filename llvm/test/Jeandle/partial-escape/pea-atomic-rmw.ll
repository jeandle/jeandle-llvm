; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -verify-each -passes='partial-escape-iterative' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -passes='require<partial-escape-analysis>' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=INPUT

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@instanceOopDesc.base_offset_in_bytes = constant i32 12
@arrayOopDesc.base_offset_in_bytes.int = constant i32 16
@VMOptions.UseCompressedOops = constant i1 true

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare void @sink(ptr addrspace(1))
declare void @safepoint()

; INPUT-LABEL: @add_int(
; INPUT: atomicrmw add
; CHECK-LABEL: @add_int(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: atomicrmw
; CHECK: add i32 %initial, %delta
; CHECK: ret i32
define i32 @add_int(i32 %initial, i32 %delta) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 %initial, ptr addrspace(1) %p, align 4
  %old = atomicrmw add ptr addrspace(1) %p, i32 %delta seq_cst, align 4
  %now = load i32, ptr addrspace(1) %p, align 4
  %result = xor i32 %old, %now
  ret i32 %result
}

; INPUT-LABEL: @exchange_long(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @exchange_long(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: atomicrmw
; CHECK: ret i64 -3
define i64 @exchange_long() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 9223372036854775807, ptr addrspace(1) %p, align 8
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 9223372036854775806 release, align 8
  %now = load i64, ptr addrspace(1) %p, align 8
  %sum = add i64 %old, %now
  ret i64 %sum
}

; INPUT-LABEL: @add_byte_wrap(
; INPUT: atomicrmw add
; CHECK-LABEL: @add_byte_wrap(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: atomicrmw
; CHECK: ret i16 -1
define i16 @add_byte_wrap() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i8 127, ptr addrspace(1) %p, align 1
  %old = atomicrmw add ptr addrspace(1) %p, i8 1 monotonic, align 1
  %now = load i8, ptr addrspace(1) %p, align 1
  %a = sext i8 %old to i16
  %b = sext i8 %now to i16
  %sum = add i16 %a, %b
  ret i16 %sum
}

; INPUT-LABEL: @default_array_add(
; INPUT: atomicrmw add
; CHECK-LABEL: @default_array_add(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: atomicrmw
; CHECK: ret i32 19
define i32 @default_array_add() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 3, i32 28, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 20
  %old = atomicrmw add ptr addrspace(1) %p, i32 19 acquire, align 4
  %now = load i32, ptr addrspace(1) %p, align 4
  %sum = add i32 %old, %now
  ret i32 %sum
}

; INPUT-LABEL: @exchange_nested(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @exchange_nested(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: atomicrmw
; CHECK: ret i1 true
define i1 @exchange_nested() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %first = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %second = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store ptr addrspace(1) %first, ptr addrspace(1) %p, align 8
  %old = atomicrmw xchg ptr addrspace(1) %p, ptr addrspace(1) %second seq_cst, align 8
  %now = load ptr addrspace(1), ptr addrspace(1) %p, align 8
  %a = icmp eq ptr addrspace(1) %old, %first
  %b = icmp eq ptr addrspace(1) %now, %second
  %both = and i1 %a, %b
  ret i1 %both
}

; INPUT-LABEL: @narrow_exchange(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @narrow_exchange(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: atomicrmw
; CHECK: ret ptr addrspace(3) %initial
define ptr addrspace(3) @narrow_exchange(ptr addrspace(3) %initial, ptr addrspace(3) %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store ptr addrspace(3) %initial, ptr addrspace(1) %p, align 4
  %old = atomicrmw xchg ptr addrspace(1) %p, ptr addrspace(3) %update acq_rel, align 4
  ret ptr addrspace(3) %old
}

; INPUT-LABEL: @add_loop(
; INPUT: atomicrmw add
; CHECK-LABEL: @add_loop(
; CHECK-NOT: @jeandle.new_instance
; CHECK: phi i32
; CHECK-NOT: atomicrmw
; CHECK: ret i32
define i32 @add_loop(i32 %limit, i32 %delta) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %sum = phi i32 [0, %entry], [%added, %loop]
  %old = atomicrmw add ptr addrspace(1) %p, i32 %delta seq_cst, align 4
  %added = add i32 %sum, %old
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  %now = load i32, ptr addrspace(1) %p, align 4
  %result = add i32 %added, %now
  ret i32 %result
}

; INPUT-LABEL: @reference_deopt_publication(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @reference_deopt_publication(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %child = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK-NOT: atomicrmw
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
  %old = atomicrmw xchg ptr addrspace(1) %p, ptr addrspace(3) %n seq_cst, align 4
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  call void @sink(ptr addrspace(1) %o)
  %isnull = icmp eq ptr addrspace(3) %old, null
  ret i1 %isnull
}

; INPUT-LABEL: @unknown_offset(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @unknown_offset(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: atomicrmw xchg
; CHECK: ret i32 %old
define i32 @unknown_offset(i64 %offset) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 %offset
  %old = atomicrmw xchg ptr addrspace(1) %p, i32 17 seq_cst, align 4
  ret i32 %old
}

; INPUT-LABEL: @overlap(
; INPUT: atomicrmw add
; CHECK-LABEL: @overlap(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store atomic i32 7
; CHECK: store atomic i32 2
; CHECK: atomicrmw add
; CHECK: ret i64 %old
define i64 @overlap() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i64 8589934599, ptr addrspace(1) %p, align 4
  %q = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw add ptr addrspace(1) %q, i64 17 seq_cst, align 8
  ret i64 %old
}

; INPUT-LABEL: @llvm_volatile(
; INPUT: atomicrmw volatile add
; CHECK-LABEL: @llvm_volatile(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: atomicrmw volatile add
; CHECK: ret i32 %old
define i32 @llvm_volatile() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  %old = atomicrmw volatile add ptr addrspace(1) %p, i32 17 seq_cst, align 4
  ret i32 %old
}

; INPUT-LABEL: @unsupported_operation(
; INPUT: atomicrmw and
; CHECK-LABEL: @unsupported_operation(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: atomicrmw and
; CHECK: ret i32 %old
define i32 @unsupported_operation(i32 %mask) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  %old = atomicrmw and ptr addrspace(1) %p, i32 %mask seq_cst, align 4
  ret i32 %old
}

; INPUT-LABEL: @late_bailout(
; INPUT: atomicrmw add
; CHECK-LABEL: @late_bailout(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store i32 7
; CHECK: %old = atomicrmw add
; CHECK: @jeandle.monitorexit_with_lightweight_lock
; CHECK: ret i32 %old
define i32 @late_bailout(ptr addrspace(1) %held, ptr %lock) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23457 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 7, ptr addrspace(1) %p, align 4
  %old = atomicrmw add ptr addrspace(1) %p, i32 17 seq_cst, align 4
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1) %held, ptr %lock)
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1) %o, ptr %lock)
  ret i32 %old
}

; An atomic must not treat a packed group as an independently defaulted cell.
; INPUT-LABEL: @packed_byte_array(
; INPUT: atomicrmw add
; CHECK-LABEL: @packed_byte_array(
; CHECK: @jeandle.new_array
; CHECK: atomicrmw add
; CHECK: ret i8 %old
define i8 @packed_byte_array(i32 %initial) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 4, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i32 %initial, ptr addrspace(1) %p, align 4
  %old = atomicrmw add ptr addrspace(1) %p, i8 1 seq_cst, align 1
  ret i8 %old
}

; INPUT-LABEL: @array_default_group(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @array_default_group(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: atomicrmw xchg
; CHECK: ret i32 0
define i32 @array_default_group() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 4, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  %old = atomicrmw xchg ptr addrspace(1) %p, i32 17 seq_cst, align 4
  ret i32 %old
}

; INPUT-LABEL: @reference_loop(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @reference_loop(
; CHECK-NOT: @jeandle.new_instance
; CHECK: phi ptr addrspace({{[13]}})
; CHECK-NOT: atomicrmw
; CHECK: ret ptr addrspace(3)
define ptr addrspace(3) @reference_loop(i32 %limit, ptr addrspace(3) %initial, ptr addrspace(3) %update) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store ptr addrspace(3) %initial, ptr addrspace(1) %p, align 4
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %previous = phi ptr addrspace(3) [%update, %entry], [%old, %loop]
  %old = atomicrmw xchg ptr addrspace(1) %p, ptr addrspace(3) %previous seq_cst, align 4
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  ret ptr addrspace(3) %old
}

; A rejected operation must materialize its value-side virtual object too.
; INPUT-LABEL: @unknown_offset_virtual_update(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @unknown_offset_virtual_update(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %child = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store atomic i32 71
; CHECK: atomicrmw xchg {{.*}} ptr addrspace(1) %child
; CHECK: ret ptr addrspace(1) %old
define ptr addrspace(1) @unknown_offset_virtual_update(i64 %offset) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %child = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %value = getelementptr i8, ptr addrspace(1) %child, i64 12
  store i32 71, ptr addrspace(1) %value, align 4
  %p = getelementptr i8, ptr addrspace(1) %o, i64 %offset
  %old = atomicrmw xchg ptr addrspace(1) %p, ptr addrspace(1) %child seq_cst, align 8
  ret ptr addrspace(1) %old
}

!java-method-compilation = !{}
