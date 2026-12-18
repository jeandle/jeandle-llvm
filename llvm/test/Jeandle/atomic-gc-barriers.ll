; RUN: opt -passes='function(insert-gc-barriers),verify' -S %s | FileCheck %s
; RUN: sed '/!java-method-compilation/d' %s | opt -passes='function(insert-gc-barriers),verify' -S | FileCheck %s --check-prefix=STUB

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1)) #0
declare hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1)) #0
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1)) #0

; Expected, rather than a separate slot load, is the SATB value. A weak CAS
; can fail spuriously even with an equal witness: use its actual success bit.
define i1 @weak_cas(ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %value) {
; CHECK-LABEL: define i1 @weak_cas(
; CHECK: call hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1) %expected)
; CHECK-NEXT: %pair = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %value release monotonic
; CHECK: [[SUCCESS:%.*]] = extractvalue { ptr addrspace(1), i1 } %pair, 1
; CHECK-NEXT: br i1 [[SUCCESS]], label %[[POST:[^, ]+]], label %[[CONT:[^, ]+]]
; CHECK: [[POST]]:
; CHECK-NEXT: call hotspotcc void @jeandle.post_barrier(ptr addrspace(1) %slot, ptr addrspace(1) %value)
; CHECK-NEXT: br label %[[CONT]]
; CHECK: [[CONT]]:
; STUB-LABEL: define i1 @weak_cas(
; STUB-NOT: call hotspotcc void @jeandle.
; STUB: ret i1
  %pair = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %value release monotonic, align 8
  %success = extractvalue { ptr addrspace(1), i1 } %pair, 1
  ret i1 %success
}

define ptr addrspace(3) @narrow_exchange(ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %value) {
; CHECK-LABEL: define ptr addrspace(3) @narrow_exchange(
; CHECK: [[EXPECTED:%.*]] = addrspacecast ptr addrspace(3) %expected to ptr addrspace(1)
; CHECK-NEXT: call hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1) [[EXPECTED]])
; CHECK-NEXT: %pair = cmpxchg ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %value acquire acquire
; CHECK: [[SUCCESS:%.*]] = extractvalue { ptr addrspace(3), i1 } %pair, 1
; CHECK-NEXT: br i1 [[SUCCESS]],
; CHECK: [[WIDE:%.*]] = addrspacecast ptr addrspace(3) %value to ptr addrspace(1)
; CHECK-NEXT: call hotspotcc void @jeandle.post_barrier(ptr addrspace(1) %slot, ptr addrspace(1) [[WIDE]])
; CHECK: ret ptr addrspace(3) %old
  %pair = cmpxchg ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %value acquire acquire, align 4
  %old = extractvalue { ptr addrspace(3), i1 } %pair, 0
  ret ptr addrspace(3) %old
}

define ptr addrspace(1) @wide_xchg(ptr addrspace(1) %slot, ptr addrspace(1) %value) {
; CHECK-LABEL: define ptr addrspace(1) @wide_xchg(
; CHECK: %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(1) %value seq_cst
; CHECK-NEXT: call hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1) %old)
; CHECK-NEXT: call hotspotcc void @jeandle.post_barrier(ptr addrspace(1) %slot, ptr addrspace(1) %value)
; CHECK-NEXT: ret ptr addrspace(1) %old
  %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(1) %value seq_cst, align 8
  ret ptr addrspace(1) %old
}

define ptr addrspace(3) @narrow_xchg(ptr addrspace(1) %slot, ptr addrspace(3) %value) {
; CHECK-LABEL: define ptr addrspace(3) @narrow_xchg(
; CHECK: %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) %value seq_cst
; CHECK-NEXT: [[OLD:%.*]] = addrspacecast ptr addrspace(3) %old to ptr addrspace(1)
; CHECK-NEXT: call hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1) [[OLD]])
; CHECK: call hotspotcc void @jeandle.post_barrier(
; CHECK: ret ptr addrspace(3) %old
  %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(3) %value seq_cst, align 4
  ret ptr addrspace(3) %old
}

define void @clear(ptr addrspace(1) %slot, ptr addrspace(1) %expected) {
; CHECK-LABEL: define void @clear(
; CHECK: call hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1) %expected)
; CHECK: cmpxchg
; CHECK-NOT: @jeandle.post_barrier
; CHECK: ret void
  %pair = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) null seq_cst seq_cst, align 8
  ret void
}

; A CAS with null expected can only overwrite null. A failed CAS overwrites
; nothing, so neither outcome needs a SATB entry.
define i1 @null_expected(ptr addrspace(1) %slot, ptr addrspace(1) %value) {
; CHECK-LABEL: define i1 @null_expected(
; CHECK-NOT: @jeandle.pre_barrier_loaded
; CHECK: %pair = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) null, ptr addrspace(1) %value
; CHECK: br i1
; CHECK: call hotspotcc void @jeandle.post_barrier
; CHECK: ret i1
  %pair = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) null, ptr addrspace(1) %value seq_cst seq_cst, align 8
  %success = extractvalue { ptr addrspace(1), i1 } %pair, 1
  ret i1 %success
}

define ptr addrspace(3) @narrow_null_expected(ptr addrspace(1) %slot, ptr addrspace(3) %value) {
; CHECK-LABEL: define ptr addrspace(3) @narrow_null_expected(
; CHECK-NOT: @jeandle.pre_barrier_loaded
; CHECK: %pair = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(3) null, ptr addrspace(3) %value
; CHECK: br i1
; CHECK: call hotspotcc void @jeandle.post_barrier
; CHECK: ret ptr addrspace(3) %old
  %pair = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(3) null, ptr addrspace(3) %value release monotonic, align 4
  %old = extractvalue { ptr addrspace(3), i1 } %pair, 0
  ret ptr addrspace(3) %old
}

define void @primitive_and_native(ptr addrspace(1) %heap, ptr %native, ptr addrspace(1) %value) {
; CHECK-LABEL: define void @primitive_and_native(
; CHECK-NOT: call
; CHECK: cmpxchg ptr addrspace(1) %heap, i32 0, i32 1
; CHECK-NEXT: %sum = atomicrmw add ptr addrspace(1) %heap, i32 1
; CHECK-NEXT: %old = atomicrmw xchg ptr %native, ptr addrspace(1) %value
; CHECK-NEXT: ret void
  %pair = cmpxchg ptr addrspace(1) %heap, i32 0, i32 1 seq_cst seq_cst, align 4
  %sum = atomicrmw add ptr addrspace(1) %heap, i32 1 seq_cst, align 4
  %old = atomicrmw xchg ptr %native, ptr addrspace(1) %value seq_cst, align 8
  ret void
}

; The split success block must preserve the backedge and exit PHIs.
define ptr addrspace(1) @loop(ptr addrspace(1) %slot, ptr addrspace(1) %value) {
; CHECK-LABEL: define ptr addrspace(1) @loop(
; CHECK: phi ptr addrspace(1)
; CHECK: cmpxchg
; CHECK: call hotspotcc void @jeandle.post_barrier
; CHECK: ret ptr addrspace(1) %old
entry:
  br label %retry
retry:
  %expected = phi ptr addrspace(1) [ null, %entry ], [ %old, %retry ]
  %pair = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %value seq_cst seq_cst, align 8
  %old = extractvalue { ptr addrspace(1), i1 } %pair, 0
  %success = extractvalue { ptr addrspace(1), i1 } %pair, 1
  br i1 %success, label %exit, label %retry
exit:
  ret ptr addrspace(1) %old
}

attributes #0 = { nounwind "gc-leaf-function" "lower-phase"="9" }
!java-method-compilation = !{}
