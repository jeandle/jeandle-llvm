; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -stop-after=finalize-isel < %s | FileCheck %s --check-prefix=MMO
; RUN: opt -passes=instcombine -S < %s | llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs | FileCheck %s --check-prefix=CANONICAL
; RUN: llc -mtriple=i386-unknown-linux-gnu -verify-machineinstrs < %s | FileCheck %s --check-prefix=I386

; The frontend rejects a short spanning two four-byte words. The remaining odd
; address has one-byte alignment, which must survive through instruction selection.
target datalayout = "e-m:e-p:64:64-p1:64:64-i64:64-n8:16:32:64-S128-ni:1"

define i16 @add_native(ptr %base, i16 %value) {
; I386-LABEL: add_native:
; I386-NOT: call
; I386: lock xaddw
; I386: retl
; CHECK-LABEL: add_native:
; CHECK-NOT: call
; CHECK: lock xaddw {{.*}}, 1(%rdi)
; CHECK: retq
; MMO-LABEL: name: add_native
; MMO: :: (load store seq_cst (s16) on %ir.address, align 1)
  %address = getelementptr i8, ptr %base, i64 1
  %old = atomicrmw add ptr %address, i16 %value seq_cst, align 1
  ret i16 %old
}

define i16 @add_heap(ptr addrspace(1) %base, i16 %value) {
; CHECK-LABEL: add_heap:
; CHECK-NOT: call
; CHECK: lock xaddw {{.*}}, 17(%rdi)
; CHECK: retq
; MMO-LABEL: name: add_heap
; MMO: :: (load store acquire (s16) on %ir.address, align 1, addrspace 1)
  %address = getelementptr i8, ptr addrspace(1) %base, i64 17
  %old = atomicrmw add ptr addrspace(1) %address, i16 %value acquire, align 1
  ret i16 %old
}

define i16 @exchange_heap(ptr addrspace(1) %address, i16 %value) {
; I386-LABEL: exchange_heap:
; I386-NOT: call
; I386: xchgw
; I386: retl
; CHECK-LABEL: exchange_heap:
; CHECK-NOT: call
; CHECK: xchgw {{.*}}, (%rdi)
; CHECK: retq
; MMO-LABEL: name: exchange_heap
; MMO: :: (load store release (s16) on %ir.address, align 1, addrspace 1)
  %old = atomicrmw xchg ptr addrspace(1) %address, i16 %value release, align 1
  ret i16 %old
}

define i1 @cas_native(ptr %address, i16 %expected, i16 %value) {
; I386-LABEL: cas_native:
; I386-NOT: call
; I386: lock cmpxchgw
; I386: retl
; CHECK-LABEL: cas_native:
; CHECK-NOT: call
; CHECK: lock cmpxchgw {{.*}}, (%rdi)
; CHECK: sete
; CHECK: retq
; MMO-LABEL: name: cas_native
; MMO: :: (load store seq_cst seq_cst (s16) on %ir.address, align 1)
  %pair = cmpxchg ptr %address, i16 %expected, i16 %value seq_cst seq_cst, align 1
  %success = extractvalue { i16, i1 } %pair, 1
  ret i1 %success
}

define i1 @weak_cas_heap(ptr addrspace(1) %address, i16 %expected, i16 %value) {
; CHECK-LABEL: weak_cas_heap:
; CHECK-NOT: call
; CHECK: lock cmpxchgw {{.*}}, (%rdi)
; CHECK: sete
; CHECK: retq
; MMO-LABEL: name: weak_cas_heap
; MMO: :: (load store release monotonic (s16) on %ir.address, align 1, addrspace 1)
  %pair = cmpxchg weak ptr addrspace(1) %address, i16 %expected, i16 %value release monotonic, align 1
  %success = extractvalue { i16, i1 } %pair, 1
  ret i1 %success
}

define i16 @cax_heap(ptr addrspace(1) %address, i16 %expected, i16 %value) {
; CHECK-LABEL: cax_heap:
; CHECK-NOT: call
; CHECK: lock cmpxchgw {{.*}}, (%rdi)
; CHECK: retq
; MMO-LABEL: name: cax_heap
; MMO: :: (load store acquire acquire (s16) on %ir.address, align 1, addrspace 1)
  %pair = cmpxchg ptr addrspace(1) %address, i16 %expected, i16 %value acquire acquire, align 1
  %old = extractvalue { i16, i1 } %pair, 0
  ret i16 %old
}

; Comparing the old value must not take the flag-producing intrinsic expansion,
; whose memory operand does not carry the original alignment and address space.
define i1 @add_compare_heap(ptr addrspace(1) %address, i16 %value) {
; CHECK-LABEL: add_compare_heap:
; CHECK-NOT: call
; CHECK: lock xaddw {{.*}}, (%rdi)
; CHECK: sete
; CHECK: retq
; MMO-LABEL: name: add_compare_heap
; MMO: :: (load store seq_cst (s16) on %ir.address, align 1, addrspace 1)
  %negative = sub i16 0, %value
  %old = atomicrmw add ptr addrspace(1) %address, i16 %value seq_cst, align 1
  %zero = icmp eq i16 %old, %negative
  ret i1 %zero
}

; A locked zero-add cannot become a possibly tearing unaligned plain load.
define i16 @zero_add(ptr addrspace(1) %address) {
; CANONICAL-LABEL: zero_add:
; CANONICAL-NOT: call
; CANONICAL: lock xaddw {{.*}}, (%rdi)
; CANONICAL: retq
; CHECK-LABEL: zero_add:
; CHECK-NOT: call
; CHECK: lock xaddw {{.*}}, (%rdi)
; CHECK: retq
; MMO-LABEL: name: zero_add
; MMO: :: (load store seq_cst (s16) on %ir.address, align 1, addrspace 1)
  %old = atomicrmw add ptr addrspace(1) %address, i16 0 seq_cst, align 1
  ret i16 %old
}

; InstCombine canonicalizes integer idempotent RMWs to OR with zero.
define i16 @zero_or(ptr addrspace(1) %address) {
; CHECK-LABEL: zero_or:
; CHECK-NOT: call
; CHECK: lock xaddw {{.*}}, (%rdi)
; CHECK: retq
; CANONICAL-LABEL: zero_or:
; CANONICAL-NOT: call
; CANONICAL: lock xaddw {{.*}}, (%rdi)
; CANONICAL: retq
; MMO-LABEL: name: zero_or
; MMO: :: (load store seq_cst (s16) on %ir.address, align 1, addrspace 1)
  %old = atomicrmw or ptr addrspace(1) %address, i16 0 seq_cst, align 1
  ret i16 %old
}

define void @unused_zero_add(ptr %address) {
; CHECK-LABEL: unused_zero_add:
; CHECK-NOT: call
; CHECK: lock addw $0, (%rdi)
; CHECK: retq
; CANONICAL-LABEL: unused_zero_add:
; CANONICAL-NOT: call
; CANONICAL: lock orl $0,
; CANONICAL: retq
  %old = atomicrmw add ptr %address, i16 0 seq_cst, align 1
  ret void
}

; With no observed value, the existing OR-zero lowering needs only a fence.
define void @unused_zero_or(ptr %address) {
; CHECK-LABEL: unused_zero_or:
; CHECK-NOT: call
; CHECK: lock orl $0,
; CHECK: retq
; CANONICAL-LABEL: unused_zero_or:
; CANONICAL-NOT: call
; CANONICAL: lock orl $0,
; CANONICAL: retq
  %old = atomicrmw or ptr %address, i16 0 seq_cst, align 1
  ret void
}

; Operations requiring a load/CAS expansion remain conservative.
define i16 @unsupported_and(ptr %address, i16 %value) {
; CHECK-LABEL: unsupported_and:
; CHECK: callq __atomic_compare_exchange@PLT
; CHECK: retq
  %old = atomicrmw and ptr %address, i16 %value seq_cst, align 1
  ret i16 %old
}

define i128 @wide_exchange(ptr %address, i128 %value) {
; CHECK-LABEL: wide_exchange:
; CHECK: callq __atomic_exchange@PLT
; CHECK: retq
  %old = atomicrmw xchg ptr %address, i128 %value seq_cst, align 8
  ret i128 %old
}

; Ordinary unaligned loads and stores have no locked-instruction guarantee.
define i16 @unaligned_load(ptr %address) {
; CHECK-LABEL: unaligned_load:
; CHECK: callq __atomic_load@PLT
; CHECK: retq
  %old = load atomic i16, ptr %address acquire, align 1
  ret i16 %old
}

define void @unaligned_store(ptr %address, i16 %value) {
; CHECK-LABEL: unaligned_store:
; CHECK: callq __atomic_store@PLT
; CHECK: retq
  store atomic i16 %value, ptr %address release, align 1
  ret void
}
