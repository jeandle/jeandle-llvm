; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/array-equals.cblog %s | FileCheck %s
;
; Equality compares raw bits for integers and canonicalizes NaNs only for
; float[] and double[]. Signed zero is observable in both floating types.

target datalayout = "e-p:64:64-p1:64:64"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)
declare hotspotcc i32 @jeandle.array_equals_float(ptr addrspace(1), ptr addrspace(1), i64)
declare hotspotcc i32 @jeandle.array_equals_double(ptr addrspace(1), ptr addrspace(1), i64)
!java-method-compilation = !{}

; CHECK-LABEL: @integer_bits(
; CHECK-NOT: call
; CHECK: ret i32 1
define i32 @integer_bits() gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  store i32 2143289344, ptr addrspace(1) %p
  store i32 2143289345, ptr addrspace(1) %q
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 4) "jeandle.memcmp.validated"
  ret i32 %r
}

; CHECK-LABEL: @nan_payload(
; CHECK-NOT: call
; CHECK: ret i32 0
define i32 @nan_payload() gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10002 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10002 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  store float 0x7FF8000000000000, ptr addrspace(1) %p
  store float 0xFFF8000020000000, ptr addrspace(1) %q
  %r = call hotspotcc i32 @jeandle.array_equals_float(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 4) "jeandle.memcmp.validated"
  ret i32 %r
}

; CHECK-LABEL: @signed_zero(
; CHECK-NOT: call
; CHECK: ret i32 1
define i32 @signed_zero() gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10003 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10003 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  store double -0.0, ptr addrspace(1) %p
  %r = call hotspotcc i32 @jeandle.array_equals_double(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 8) "jeandle.memcmp.validated"
  ret i32 %r
}

; A typed comparison cannot use a partial element as an entire floating value.
; CHECK-LABEL: @partial_double(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_array(
; CHECK: call hotspotcc i32 @jeandle.array_equals_double(
define i32 @partial_double(ptr addrspace(1) %other) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10003 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %r = call hotspotcc i32 @jeandle.array_equals_double(ptr addrspace(1) %p, ptr addrspace(1) %other, i64 4) "jeandle.memcmp.validated"
  ret i32 %r
}

; Equal storage width alone does not authorize Java floating-point semantics.
; CHECK-LABEL: @integer_as_float(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_array(
; CHECK: call hotspotcc i32 @jeandle.array_equals_float(
define i32 @integer_as_float(ptr addrspace(1) %other) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %r = call hotspotcc i32 @jeandle.array_equals_float(ptr addrspace(1) %p, ptr addrspace(1) %other, i64 4) "jeandle.memcmp.validated"
  ret i32 %r
}

; A concrete operand can only be read unconditionally with a complete-window proof.
; CHECK-LABEL: @unchecked_float(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_array(
; CHECK: call hotspotcc i32 @jeandle.array_equals_float(
define i32 @unchecked_float(ptr addrspace(1) %other) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10002 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %r = call hotspotcc i32 @jeandle.array_equals_float(ptr addrspace(1) %p, ptr addrspace(1) %other, i64 8)
  ret i32 %r
}
