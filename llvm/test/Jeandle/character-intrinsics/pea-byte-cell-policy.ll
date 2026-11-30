; RUN: opt -S -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog -verify-each %s | FileCheck %s --check-prefixes=CHECK,DEFAULT
; RUN: opt -S -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-pea-max-array-length=64 -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog -verify-each %s | FileCheck %s --check-prefixes=CHECK,LOW
; RUN: opt -S -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-pea-max-array-length=256 -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog -verify-each %s | FileCheck %s --check-prefixes=CHECK,HIGH
; RUN: opt -S -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg,character-intrinsic-specialization' -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog -verify-each %s | FileCheck %s --check-prefixes=CHECK,DEFAULT
; RUN: sed 's/e-p:64/E-p:64/' %s | opt -S -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog -verify-each | FileCheck %s --check-prefixes=CHECK,DEFAULT
;
; The source's physical element count determines the scalar opportunity.
; A destination alone does not justify splitting an oversized UTF16 source.
target datalayout = "e-p:64:64-p1:64:64"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.encode_array(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1, i1)
declare void @publish(ptr addrspace(1))
declare i32 @personality(...)
!java-method-compilation = !{}

; CHECK-LABEL: @source128(
; DEFAULT-NOT: call
; DEFAULT-NOT: invoke
; DEFAULT: ret i32 64
; HIGH-NOT: call
; HIGH-NOT: invoke
; HIGH: ret i32 64
; LOW: @jeandle.new_array{{.*}}i32 128,
; LOW: @jeandle.new_array{{.*}}i32 64,
; LOW-NOT: pea.copy.elem
; LOW: @jeandle.encode_array
; LOW: ret i32
define i32 @source128() gc "hotspotgc" personality ptr @personality {
entry:
  %src = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 128, i32 144, i32 16, i32 100, i1 false, i1 false) to label %alloc unwind label %u
alloc:
  %dst = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 64, i32 80, i32 16, i32 100, i1 false, i1 false) to label %encode unwind label %u
encode:
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 64, i1 true, i1 false)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @source130(
; DEFAULT: @jeandle.new_array{{.*}}i32 130,
; DEFAULT: @jeandle.new_array{{.*}}i32 65,
; DEFAULT-NOT: pea.copy.elem
; DEFAULT: @jeandle.encode_array
; DEFAULT: ret i32
; LOW: @jeandle.new_array{{.*}}i32 130,
; LOW: @jeandle.new_array{{.*}}i32 65,
; LOW-NOT: pea.copy.elem
; LOW: @jeandle.encode_array
; LOW: ret i32
; HIGH-NOT: call
; HIGH-NOT: invoke
; HIGH: ret i32 65
define i32 @source130() gc "hotspotgc" personality ptr @personality {
entry:
  %src = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 130, i32 152, i32 16, i32 100, i1 false, i1 false) to label %alloc unwind label %u
alloc:
  %dst = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 65, i32 88, i32 16, i32 100, i1 false, i1 false) to label %encode unwind label %u
encode:
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 65, i1 true, i1 false)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @published_source(
; CHECK: @jeandle.new_array{{.*}}i32 128,
; CHECK: @jeandle.new_array{{.*}}i32 64,
; CHECK: call void @publish
; CHECK-NOT: pea.copy.elem
; CHECK: @jeandle.encode_array
; CHECK: ret i32
define i32 @published_source() gc "hotspotgc" personality ptr @personality {
entry:
  %src = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 128, i32 144, i32 16, i32 100, i1 false, i1 false) to label %alloc unwind label %u
alloc:
  %dst = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 64, i32 80, i32 16, i32 100, i1 false, i1 false) to label %encode unwind label %u
encode:
  call void @publish(ptr addrspace(1) %src)
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 64, i1 true, i1 false)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; A short concrete conversion retains byte cells for forwarding nearby stores.
; CHECK-LABEL: @external2(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: load atomic i16
; CHECK: load atomic i8
; CHECK: load atomic i8
; CHECK-NOT: @jeandle.encode_array
; CHECK: ret i32
define i32 @external2(ptr addrspace(1) %src) gc "hotspotgc" personality ptr @personality {
entry:
  %dst = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false) to label %encode unwind label %u
encode:
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 2, i1 true, i1 false)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}
