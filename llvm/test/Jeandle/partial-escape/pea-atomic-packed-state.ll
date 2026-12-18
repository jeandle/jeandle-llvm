; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefixes=CHECK,LE
; RUN: sed 's/e-p:64:64/E-p:64:64/' %s | opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog | FileCheck %s --check-prefixes=CHECK,BE
; RUN: opt -S -verify-each -passes='partial-escape-iterative' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefixes=ITER
; RUN: opt -S -passes='require<partial-escape-analysis>' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=INPUT
; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-pea-loop-fixpoint-max-iters=1 -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=FALLBACK

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@instanceOopDesc.base_offset_in_bytes = constant i32 12
@VMOptions.UseCompressedOops = constant i1 true
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare void @sink(ptr addrspace(1))
declare void @safepoint()

; The updated group is 0x0102030405060708. Deopt expands it to physical
; byte elements in memory order; publication replays the same whole i64.
; INPUT-LABEL: @constant_deopt_publication(
; INPUT: cmpxchg
; CHECK-LABEL: @constant_deopt_publication(
; CHECK: @jeandle.new_array
; CHECK-NOT: cmpxchg
; CHECK: call void @safepoint() [ "deopt"(i32 99, i32 99, i64 262157, i64 12347, i32 8,
; LE-SAME: i64 68719476746, i8 8, i64 73014444042, i8 7, i64 77309411338, i8 6, i64 81604378634, i8 5, i64 85899345930, i8 4, i64 90194313226, i8 3, i64 94489280522, i8 2, i64 98784247818, i8 1,
; BE-SAME: i64 68719476746, i8 1, i64 73014444042, i8 2, i64 77309411338, i8 3, i64 81604378634, i8 4, i64 85899345930, i8 5, i64 90194313226, i8 6, i64 94489280522, i8 7, i64 98784247818, i8 8,
; CHECK-SAME: i64 524300, i32 0) ]
; CHECK: store atomic i64 72623859790382856, {{.*}} unordered, align 8
; CHECK: call void @sink(ptr addrspace(1) %o)
; CHECK: ret i64 7
; ITER-LABEL: @constant_deopt_publication(
; ITER-NOT: cmpxchg
; ITER: call void @safepoint()
; ITER: store atomic i64 72623859790382856
; ITER: ret i64 7
define i64 @constant_deopt_publication() gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 7, ptr addrspace(1) %p, align 8
  %pair = cmpxchg ptr addrspace(1) %p, i64 7, i64 72623859790382856 seq_cst seq_cst, align 8
  %old = extractvalue {i64, i1} %pair, 0
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  call void @sink(ptr addrspace(1) %o)
  ret i64 %old
}

; Dynamic update expressions must dominate descriptor projection and replay.
; INPUT-LABEL: @dynamic_deopt_publication(
; INPUT: cmpxchg
; CHECK-LABEL: @dynamic_deopt_publication(
; CHECK: %[[EQ:.*]] = icmp eq i64 %initial, %expected
; CHECK: %[[NEW:.*]] = select i1 %[[EQ]], i64 %update, i64 %initial
; CHECK-NOT: cmpxchg
; LE: trunc i64 %[[NEW]] to i8
; BE: lshr i64 %[[NEW]], 56
; CHECK: call void @safepoint() [ "deopt"(
; CHECK-SAME: i64 12347, i32 8,
; CHECK: store atomic i64 %[[NEW]], {{.*}} unordered, align 8
; CHECK: call void @sink(ptr addrspace(1) %o)
; CHECK: ret i64 %initial
; ITER-LABEL: @dynamic_deopt_publication(
; ITER: icmp eq i64 %initial, %expected
; ITER: %[[VALUE:.*]] = select i1 {{.*}}, i64 %update, i64 %initial
; ITER-NOT: cmpxchg
; ITER: call void @safepoint()
; ITER: store atomic i64 %[[VALUE]]
; ITER: ret i64 %initial
define i64 @dynamic_deopt_publication(i64 %initial, i64 %expected, i64 %update) gc "hotspotgc" {
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  store i64 %initial, ptr addrspace(1) %p, align 8
  %pair = cmpxchg ptr addrspace(1) %p, i64 %expected, i64 %update seq_cst seq_cst, align 8
  %old = extractvalue {i64, i1} %pair, 0
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  call void @sink(ptr addrspace(1) %o)
  ret i64 %old
}

; A group exists on only one incoming branch; the other has Java defaults.
; INPUT-LABEL: @branch_default_merge(
; INPUT: atomicrmw xchg
; CHECK-LABEL: @branch_default_merge(
; CHECK-NOT: @jeandle.new_array
; CHECK: %[[PHI:.*]] = phi i64 [ %update, %write ], [ 0, %entry ]
; CHECK-NOT: atomicrmw
; CHECK: ret i64 %[[PHI]]
; ITER-LABEL: @branch_default_merge(
; ITER-NOT: @jeandle.new_array
; ITER-NOT: atomicrmw
; ITER: select i1 %choose, i64 %update, i64 0
define i64 @branch_default_merge(i1 %choose, i64 %update) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  br i1 %choose, label %write, label %join
write:
  %old = atomicrmw xchg ptr addrspace(1) %p, i64 %update seq_cst, align 8
  br label %join
join:
  %now = load i64, ptr addrspace(1) %p, align 8
  ret i64 %now
}

; Existing loop shells must also carry a packed group rather than a byte cell.
; INPUT-LABEL: @loop_add(
; INPUT: atomicrmw add
; CHECK-LABEL: @loop_add(
; CHECK-NOT: @jeandle.new_array
; CHECK: phi i64
; CHECK: add i64
; CHECK-NOT: atomicrmw
; CHECK: ret i64
; ITER-LABEL: @loop_add(
; ITER-NOT: @jeandle.new_array
; ITER: phi i64
; ITER-NOT: atomicrmw
; ITER: ret i64
; FALLBACK-LABEL: @loop_add(
; FALLBACK: @jeandle.new_array
; FALLBACK: atomicrmw add
; FALLBACK-NOT: pea.atomic.value
; FALLBACK: ret i64
define i64 @loop_add(i32 %limit, i64 %delta) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12347 to ptr), i32 8, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  br label %header
header:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %more = icmp ult i32 %i, %limit
  br i1 %more, label %body, label %exit
body:
  %old = atomicrmw add ptr addrspace(1) %p, i64 %delta seq_cst, align 8
  %next = add i32 %i, 1
  br label %header
exit:
  %now = load i64, ptr addrspace(1) %p, align 8
  ret i64 %now
}

!java-method-compilation = !{}
