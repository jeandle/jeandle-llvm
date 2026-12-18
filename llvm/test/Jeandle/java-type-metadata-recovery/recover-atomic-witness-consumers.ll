; RUN: opt -S -verify-each -passes='recover-type-info,type-check-elimination' -jeandle-vm-callback-log=%S/Inputs/recover-atomic-witness.cblog %s | FileCheck %s

; Recovered atomic witness metadata must reach JavaType's consumers.
declare i1 @jeandle.check_instanceof(ptr, ptr addrspace(1) nonnull)

define i1 @xchg_p1(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(1) %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  %r = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 7 to ptr), ptr addrspace(1) nonnull %w)
  ret i1 %r
}
; CHECK-LABEL: @xchg_p1(
; CHECK: %w = atomicrmw xchg
; CHECK: ret i1 true

define i1 @xchg_p3(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(3) %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(3) %new seq_cst
  %decoded = addrspacecast ptr addrspace(3) %w to ptr addrspace(1)
  %r = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 7 to ptr), ptr addrspace(1) nonnull %decoded)
  ret i1 %r
}
; CHECK-LABEL: @xchg_p3(
; CHECK: %w = atomicrmw xchg
; CHECK: ret i1 true

define i1 @cmpxchg_p1(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(1) %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) null, ptr addrspace(1) %new seq_cst seq_cst
  %w = extractvalue { ptr addrspace(1), i1 } %pair, 0
  %r = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 7 to ptr), ptr addrspace(1) nonnull %w)
  ret i1 %r
}
; CHECK-LABEL: @cmpxchg_p1(
; CHECK: %pair = cmpxchg
; CHECK: ret i1 true

define i1 @cmpxchg_p3(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(3) %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(3) null, ptr addrspace(3) %new seq_cst seq_cst
  %w = extractvalue { ptr addrspace(3), i1 } %pair, 0
  %decoded = addrspacecast ptr addrspace(3) %w to ptr addrspace(1)
  %r = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 7 to ptr), ptr addrspace(1) nonnull %decoded)
  ret i1 %r
}
; CHECK-LABEL: @cmpxchg_p3(
; CHECK: %pair = cmpxchg
; CHECK: ret i1 true

; Arbitrary instructions and non-cmpxchg aggregates do not define Java types.
define i1 @unrelated_metadata(ptr addrspace(1) %value) #0 {
  %pair = insertvalue { ptr addrspace(1), i1 } poison, ptr addrspace(1) %value, 0
  %w = extractvalue { ptr addrspace(1), i1 } %pair, 0, !java-klass !0
  %r = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 7 to ptr), ptr addrspace(1) nonnull %w)
  ret i1 %r
}
; CHECK-LABEL: @unrelated_metadata(
; CHECK: %r = call i1 @jeandle.check_instanceof
; CHECK: ret i1 %r

; Non-oop atomic results cannot turn into typed oops through a cast.
define i1 @native_result_metadata(ptr %addr) #0 {
  %native = atomicrmw xchg ptr %addr, ptr null seq_cst, !java-klass !0
  %w = addrspacecast ptr %native to ptr addrspace(1)
  %r = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 7 to ptr), ptr addrspace(1) nonnull %w)
  ret i1 %r
}
; CHECK-LABEL: @native_result_metadata(
; CHECK: %r = call i1 @jeandle.check_instanceof
; CHECK: ret i1 %r

attributes #0 = { "java-method"="0" }
!java-method-compilation = !{}
!0 = !{i64 7}
