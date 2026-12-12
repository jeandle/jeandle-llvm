; RUN: opt -passes='function(insert-gc-barriers)' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='function(insert-gc-barriers,instcombine)' -verify-each -S %s | FileCheck %s --check-prefix=SUCCESS
; RUN: opt -passes='function(insert-gc-barriers),jeandle-oop-comparisons' -verify-each -S %s | FileCheck %s --check-prefix=ATOMIC
; RUN: sed 's/^define hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %old) #0 { ret void }/declare hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3)) #0/' %s | opt -passes=insert-gc-barriers -verify-each -S | FileCheck %s --check-prefix=WIDE
; RUN: sed '/^define hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow/s/addrspace(3)/addrspace(1)/' %s | opt -passes=insert-gc-barriers -verify-each -S | FileCheck %s --check-prefix=WIDE
; RUN: sed '/^define hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow/s/%old)/byval(i32) %old)/' %s | opt -passes=insert-gc-barriers -verify-each -S | FileCheck %s --check-prefix=WIDE
; RUN: sed '/^define hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow/s/%old)/dereferenceable(4) %old)/' %s | opt -passes=insert-gc-barriers -verify-each -S | FileCheck %s --check-prefix=WIDE

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1)) #0
declare hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1)) #0
define hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %old) #0 { ret void }
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1)) #0

define ptr addrspace(3) @clear(ptr addrspace(1) %slot) #1 {
; WIDE-LABEL: define ptr addrspace(3) @clear(
; WIDE: %old = atomicrmw xchg
; WIDE-NEXT: [[OLD:%.*]] = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
; WIDE-NEXT: call hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1) [[OLD]])
; WIDE-NEXT: ret ptr addrspace(3) %old
; CHECK-LABEL: define ptr addrspace(3) @clear(
; CHECK: call hotspotcc void @jeandle.pre_barrier(
; CHECK-NEXT: store atomic
; CHECK-NEXT: %old = atomicrmw xchg
; CHECK-NEXT: call hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %old)
; CHECK-NEXT: ret ptr addrspace(3) %old
  store atomic ptr addrspace(3) addrspacecast (ptr addrspace(1) null to ptr addrspace(3)), ptr addrspace(1) %slot unordered, align 4
  %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) null seq_cst, align 4
  ret ptr addrspace(3) %old
}

define ptr addrspace(1) @return_wide(ptr addrspace(1) %slot) #1 {
; CHECK-LABEL: define ptr addrspace(1) @return_wide(
; CHECK: %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) null
; CHECK-NEXT: %witness = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
; CHECK-NEXT: call hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1) %witness)
; CHECK-NEXT: ret ptr addrspace(1) %witness
  %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) null seq_cst, align 4
  %witness = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
  ret ptr addrspace(1) %witness
}

define ptr addrspace(3) @guarded(ptr addrspace(1) %slot, ptr addrspace(1) noundef %arg, ptr addrspace(3) %value) #1 {
; CHECK-LABEL: define ptr addrspace(3) @guarded(
; CHECK: null.edge:
; CHECK-NEXT: %first = cmpxchg weak
; CHECK-NEXT: [[OK:%.*]] = extractvalue { ptr addrspace(3), i1 } %first, 1
; CHECK-NEXT: br i1 [[OK]],
; CHECK: call hotspotcc void @jeandle.post_barrier(
; CHECK: call hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %value)
; CHECK-NEXT: %second = cmpxchg
; CHECK-NEXT: %both = cmpxchg weak
; CHECK-NEXT: %witness = extractvalue { ptr addrspace(3), i1 } %both, 0
; CHECK-NEXT: call hotspotcc void @jeandle.pre_barrier(
; CHECK-NEXT: store atomic
; CHECK-NEXT: ret ptr addrspace(3) %witness
  %encoded = addrspacecast ptr addrspace(1) %arg to ptr addrspace(3)
  %isnull = icmp eq ptr addrspace(1) %arg, null
  br i1 %isnull, label %null.edge, label %other
null.edge:
  %first = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(3) %encoded, ptr addrspace(3) %value seq_cst seq_cst, align 4
  %second = cmpxchg ptr addrspace(1) %slot, ptr addrspace(3) %value, ptr addrspace(3) %encoded seq_cst seq_cst, align 4
  %both = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(3) %encoded, ptr addrspace(3) %encoded seq_cst seq_cst, align 4
  %witness = extractvalue { ptr addrspace(3), i1 } %both, 0
  store atomic ptr addrspace(3) %encoded, ptr addrspace(1) %slot unordered, align 4
  ret ptr addrspace(3) %witness
other:
  ret ptr addrspace(3) %encoded
}

attributes #0 = { nounwind "gc-leaf-function" "lower-phase"="9" }
attributes #1 = { "java-method"="0" "use-compressed-oops" }
!java-method-compilation = !{}

define i1 @null_xchg(ptr addrspace(1) %slot) #1 {
; ATOMIC-LABEL: @null_xchg(
; ATOMIC: %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) null seq_cst
; ATOMIC-NEXT: call hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %old)
; ATOMIC-NEXT: %empty = icmp eq ptr addrspace(3) %old, null
  %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) null seq_cst, align 4
  %wide = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %wide, null
  ret i1 %empty
}

define i1 @null_cax(ptr addrspace(1) %slot) #1 {
; SUCCESS-LABEL: @null_cax(
; SUCCESS: %cas = cmpxchg
; SUCCESS-NEXT: [[SUCCESS:%.*]] = extractvalue { ptr addrspace(3), i1 } %cas, 1
; SUCCESS-NEXT: ret i1 [[SUCCESS]]
; ATOMIC-LABEL: @null_cax(
; ATOMIC: %cas = cmpxchg ptr addrspace(1) %slot, ptr addrspace(3) null, ptr addrspace(3) null acquire monotonic
; ATOMIC-NEXT: %old = extractvalue { ptr addrspace(3), i1 } %cas, 0
; ATOMIC-NEXT: %empty = icmp eq ptr addrspace(3) %old, null
  %cas = cmpxchg ptr addrspace(1) %slot, ptr addrspace(3) null, ptr addrspace(3) null acquire monotonic, align 4
  %old = extractvalue { ptr addrspace(3), i1 } %cas, 0
  %wide = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %wide, null
  ret i1 %empty
}

; A raw native slot has no Java reference storage contract.
define i1 @native_xchg(ptr %slot) #1 {
; ATOMIC-LABEL: @native_xchg(
; ATOMIC: %wide = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
; ATOMIC-NEXT: %empty = icmp eq ptr addrspace(1) %wide, null
  %old = atomicrmw xchg ptr %slot, ptr addrspace(3) null seq_cst, align 4
  %wide = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %wide, null
  ret i1 %empty
}

define i1 @weak_null_witness(ptr addrspace(1) %slot) #1 {
; SUCCESS-LABEL: @weak_null_witness(
; SUCCESS: %cas = cmpxchg weak
; SUCCESS-NEXT: %old = extractvalue { ptr addrspace(3), i1 } %cas, 0
; SUCCESS-NEXT: %empty = icmp eq ptr addrspace(3) %old, null
; SUCCESS-NEXT: ret i1 %empty
  %cas = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(3) null, ptr addrspace(3) null acquire monotonic, align 4
  %old = extractvalue { ptr addrspace(3), i1 } %cas, 0
  %wide = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %wide, null
  ret i1 %empty
}

define i1 @implicit_xchg(ptr addrspace(1) %slot) #1 {
; ATOMIC-LABEL: @implicit_xchg(
; ATOMIC: %wide = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
; ATOMIC-NEXT: call hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1) %wide)
; ATOMIC-NEXT: %empty = icmp eq ptr addrspace(1) %wide, null
  %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) null seq_cst, align 4
  %wide = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %wide, null
  br i1 %empty, label %nil, label %nonzero, !make.implicit !0
nil:
  ret i1 true
nonzero:
  ret i1 false
}

!0 = !{}
