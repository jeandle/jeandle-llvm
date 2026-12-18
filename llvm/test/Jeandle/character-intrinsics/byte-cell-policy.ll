; RUN: opt -S -passes=character-intrinsic-specialization -verify-each %s | FileCheck %s --check-prefixes=CHECK,DEFAULT
; RUN: opt -S -passes=character-intrinsic-specialization -jeandle-pea-max-array-length=64 -verify-each %s | FileCheck %s --check-prefixes=CHECK,LOW
; RUN: opt -S -passes=character-intrinsic-specialization -jeandle-pea-max-array-length=256 -verify-each %s | FileCheck %s --check-prefixes=CHECK,HIGH
; RUN: opt -S -passes=character-intrinsic-specialization -jeandle-pea=false -verify-each %s | FileCheck %s --check-prefixes=CHECK,OFF
; RUN: sed 's/e-p:64/E-p:64/' %s | opt -S -passes=character-intrinsic-specialization -verify-each | FileCheck %s --check-prefixes=CHECK,DEFAULT
;
; A local allocation justifies byte-cell reads only while its physical array
; can become scalar fields. Otherwise short operations use native UTF16 words.
target datalayout = "e-p:64:64-p1:64:64"
@arrayOopDesc.base_offset_in_bytes.byte = constant i32 16

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.encode_array(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1, i1)
declare void @publish(ptr addrspace(1))

; CHECK-LABEL: @source128(
; DEFAULT: load atomic i8
; DEFAULT: load atomic i8
; HIGH: load atomic i8
; HIGH: load atomic i8
; LOW-NOT: load atomic i8
; LOW: load atomic i16
; OFF-NOT: load atomic i8
; OFF: load atomic i16
; CHECK: store atomic i8
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @source128(ptr addrspace(1) %dst) {
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 128, i32 144, i32 16, i32 100, i1 false, i1 false)
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 1, i1 true, i1 false)
  ret i32 %r
}

; CHECK-LABEL: @source130(
; DEFAULT-NOT: load atomic i8
; DEFAULT: load atomic i16
; LOW-NOT: load atomic i8
; LOW: load atomic i16
; OFF-NOT: load atomic i8
; OFF: load atomic i16
; HIGH: load atomic i8
; HIGH: load atomic i8
; CHECK: store atomic i8
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @source130(ptr addrspace(1) %dst) {
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 130, i32 152, i32 16, i32 100, i1 false, i1 false)
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 1, i1 true, i1 false)
  ret i32 %r
}

; CHECK-LABEL: @published_source(
; CHECK: call void @publish
; CHECK-NOT: load atomic i8
; CHECK: load atomic i16
; CHECK: store atomic i8
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @published_source(ptr addrspace(1) %dst) {
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 128, i32 144, i32 16, i32 100, i1 false, i1 false)
  call void @publish(ptr addrspace(1) %src)
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 1, i1 true, i1 false)
  ret i32 %r
}

; CHECK-LABEL: @unknown_initialization(
; CHECK-NOT: load atomic i8
; CHECK: load atomic i16
; CHECK: store atomic i8
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @unknown_initialization(ptr addrspace(1) %dst, i1 %uninitialized) {
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 128, i32 144, i32 16, i32 100, i1 %uninitialized, i1 false)
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 1, i1 true, i1 false)
  ret i32 %r
}

; Initializer loops can still be fully unrolled before PEA. Their symbolic
; accesses alone must not force word reads before that cluster runs.
; CHECK-LABEL: @initializer_loop(
; CHECK: store atomic i8
; DEFAULT: load atomic i8
; DEFAULT: load atomic i8
; HIGH: load atomic i8
; HIGH: load atomic i8
; LOW-NOT: load atomic i8
; LOW: load atomic i16
; OFF-NOT: load atomic i8
; OFF: load atomic i16
; CHECK: store atomic i8
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @initializer_loop(ptr addrspace(1) %dst, i8 %value) {
entry:
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 128, i32 144, i32 16, i32 100, i1 false, i1 false)
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %off = add i64 %i, 16
  %p = getelementptr i8, ptr addrspace(1) %src, i64 %off
  store atomic i8 %value, ptr addrspace(1) %p unordered, align 1
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, 128
  br i1 %more, label %loop, label %encode
encode:
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 1, i1 true, i1 false)
  ret i32 %r
}
