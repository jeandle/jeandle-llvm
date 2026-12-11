; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog %s | FileCheck %s

; A mismatch in the first i16 must mask a possibly poison third byte.
target datalayout = "e-p:64:64-p1:64:64"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)

; CHECK-LABEL: @both_virtual(
; CHECK-NOT: @jeandle.memcmp
; CHECK: select i1 %{{[^,]+}}, i1 %{{[^,]+}}, i1 false
define i32 @both_virtual(i8 noundef %x, i8 %tail, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %t = getelementptr i8, ptr addrspace(1) %a, i64 18
  store i8 %x, ptr addrspace(1) %p
  store i8 %tail, ptr addrspace(1) %t
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false)
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 3)
  ret i32 %r
}

; CHECK-LABEL: @real_operand(
; CHECK-NOT: @jeandle.memcmp
; CHECK: select i1 %{{[^,]+}}, i1 %{{[^,]+}}, i1 false
define i32 @real_operand(i8 noundef %x, i8 %tail, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %t = getelementptr i8, ptr addrspace(1) %a, i64 18
  store i8 %x, ptr addrspace(1) %p
  store i8 %tail, ptr addrspace(1) %t
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 3)
  ret i32 %r
}

; Every word of a long window after the first is read through the running
; result, so a mismatch leaves the remaining loads on the first word's address.
; CHECK-LABEL: @long_real_operand(
; CHECK-NOT: @jeandle.memcmp
; CHECK: load i64, ptr addrspace(1) %real
; CHECK-COUNT-2: select i1 %{{[^,]+}}, ptr addrspace(1) %{{[^,]+}}, ptr addrspace(1) %real
; CHECK-NEXT: load i64
; CHECK-NOT: load
; CHECK: ret i32
define i32 @long_real_operand(i8 noundef %x, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 20, i32 40, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i8 %x, ptr addrspace(1) %p
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 17)
  ret i32 %r
}

; A defined byte in a packed vector remains readable when other lanes are poison.
; CHECK-LABEL: @packed_lane(
; CHECK: freeze <4 x i8> %packed
; CHECK-NOT: @jeandle.memcmp
; CHECK: ret i32
define i32 @packed_lane(i8 noundef %x, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 4, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %packed = insertelement <4 x i8> poison, i8 %x, i32 0
  store <4 x i8> %packed, ptr addrspace(1) %p, align 4
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 1)
  ret i32 %r
}

!java-method-compilation = !{}
