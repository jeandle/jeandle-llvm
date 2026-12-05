; RUN: opt -S -passes=character-intrinsic-specialization -verify-each %s | FileCheck %s
;
; A local destination cannot justify full expansion of a UTF16 byte source
; that must remain physical. Character sources retain destination opportunities.
target datalayout = "e-p:64:64-p1:64:64"
target triple = "x86_64-unknown-linux-gnu"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.encode_array(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1, i1)

; CHECK-LABEL: @source130_symbolic(
; CHECK: store atomic i8 %value
; CHECK-NOT: load atomic
; CHECK: call hotspotcc i32 @jeandle.encode_array
; CHECK: ret i32
define i32 @source130_symbolic(i8 %value, i64 %index) {
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 130, i32 152, i32 16, i32 100, i1 false, i1 false)
  %dst = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 17, i32 40, i32 16, i32 100, i1 false, i1 false)
  %bounded = and i64 %index, 127
  %offset = add i64 %bounded, 16
  %p = getelementptr i8, ptr addrspace(1) %src, i64 %offset
  store atomic i8 %value, ptr addrspace(1) %p unordered, align 1
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 17, i1 true, i1 false)
  ret i32 %r
}

; CHECK-LABEL: @source128(
; CHECK: load atomic i8
; CHECK: load atomic i8
; CHECK: store atomic i8
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @source128(ptr addrspace(1) %dst) {
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 128, i32 144, i32 16, i32 100, i1 false, i1 false)
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 17, i1 true, i1 false)
  ret i32 %r
}

; CHECK-LABEL: @external_chars_local_destination(
; CHECK: load atomic i16
; CHECK: store atomic i8
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @external_chars_local_destination(ptr addrspace(1) %src) {
  %dst = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 17, i32 40, i32 16, i32 100, i1 false, i1 false)
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 17, i1 false, i1 false)
  ret i32 %r
}
