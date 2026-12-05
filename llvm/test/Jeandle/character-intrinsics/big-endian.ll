; RUN: opt -S -passes='character-intrinsic-specialization,instcombine,simplifycfg' -verify-each %s | FileCheck %s

target datalayout = "E-p:64:64-p1:64:64"
@arrayOopDesc.base_offset_in_bytes.byte = constant i32 16
declare hotspotcc i32 @jeandle.encode_array(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1, i1)

; The native UTF16 word is independent of byte order. Truncation selects
; the low byte of the character on both big- and little-endian targets.
; CHECK-LABEL: @encode(
; CHECK: [[WORD:%.*]] = load atomic i16, ptr addrspace(1) {{.*}} unordered, align 2
; CHECK: icmp ugt i16 [[WORD]], 255
; CHECK: br i1
; CHECK: [[LOW:%.*]] = trunc {{.*}}i16 [[WORD]] to i8
; CHECK: store atomic i8 [[LOW]], ptr addrspace(1) {{.*}} unordered, align 1
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @encode(ptr addrspace(1) %src, ptr addrspace(1) %dst) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 1, i1 true, i1 false)
  ret i32 %r
}
