; RUN: split-file %s %t
; RUN: not opt -jeandle -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -S %t/missing.ll 2>&1 | FileCheck %s --check-prefix=MISSING
; RUN: not opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -S %t/missing.ll 2>&1 | FileCheck %s --check-prefix=MISSING
; RUN: not opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -S %t/global.ll 2>&1 | FileCheck %s --check-prefix=GLOBAL
; RUN: not opt -passes=expand-narrow-oop-cast -S %t/alias.ll 2>&1 | FileCheck %s --check-prefix=ALIAS
; RUN: not opt -passes=verify-jeandle-oop-casts -S %t/missing.ll 2>&1 | FileCheck %s --check-prefix=RESIDUAL
; RUN: not opt -passes=verify-jeandle-oop-casts -S %t/call.ll 2>&1 | FileCheck %s --check-prefix=CALL
; RUN: sed 's/ptr addrspace(3) %v) \[ "deopt"() \]/i32 0)/' %t/call.ll > %t/mismatched.ll
; RUN: not opt -passes=verify-jeandle-oop-casts -S %t/mismatched.ll 2>&1 | FileCheck %s --check-prefix=CALL
; RUN: not opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -S %t/declaration.ll 2>&1 | FileCheck %s --check-prefix=DEFINITION
; RUN: opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S %t/unused.ll | FileCheck %s --check-prefix=UNUSED
; UNUSED-LABEL: define {{.*}}@literal(
; UNUSED: ret ptr addrspace(3) null

; RUN: opt -passes='java-operation-lower<phase=0>' -verify-each -S %t/wrong-phase.ll | FileCheck %s --check-prefix=EARLY
; RUN: not opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -S %t/wrong-phase.ll 2>&1 | FileCheck %s --check-prefix=PHASE
; EARLY: call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop
; PHASE: error: @method: invalid oop conversion call to @jeandle.decode_heap_oop
; RUN: not opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -S %t/inline-fail.ll 2>&1 | FileCheck %s --check-prefix=INLINE-FAIL
; RUN: sed 's/%n = addrspacecast ptr addrspace(1) %v to ptr addrspace(3)/%n = call hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) %v)/' %t/inline-fail.ll > %t/direct-inline-fail.ll
; RUN: not opt -passes='java-operation-lower<phase=9>' -S %t/direct-inline-fail.ll 2>&1 | FileCheck %s --check-prefix=INLINE-FAIL
; RUN: not opt -passes='java-operation-lower<phase=9>' -S %t/recursive.ll 2>&1 | FileCheck %s --check-prefix=RECURSIVE
; RECURSIVE: error: @{{[^:]+}}: cannot inline @jeandle.g1_pre_barrier_loaded_narrow: recursive call
; INLINE-FAIL: error: @store: cannot inline @jeandle.encode_heap_oop: incompatible GC
; RUN: sed 's/"statepoint-example"/"hotspotgc"/' %t/inline-fail.ll > %t/inline-ok.ll
; RUN: opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -verify-each -print-after=expand-narrow-oop-cast,verify-jeandle-oop-casts -disable-output %t/inline-ok.ll 2>&1 | FileCheck %s --check-prefix=BOUNDARIES
; BOUNDARIES: IR Dump After ExpandNarrowOopCast
; BOUNDARIES: call hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop
; BOUNDARIES: IR Dump After VerifyJeandleOopCasts
; BOUNDARIES: call hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop
; RUN: opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S %t/inline-ok.ll | FileCheck %s --check-prefix=INLINE-OK
; INLINE-OK-NOT: @jeandle.encode_heap_oop
; INLINE-OK: define {{.*}}@store(
; INLINE-OK-NOT: @jeandle.encode_heap_oop
; INLINE-OK: ret ptr addrspace(3)
; RUN: opt -passes='function(require<domtree>,require<memoryssa>),expand-narrow-oop-cast,function(require<domtree>,require<memoryssa>)' -debug-pass-manager -disable-output %t/inline-fail.ll 2>&1 | FileCheck %s --check-prefix=ANALYSIS
; ANALYSIS: Running analysis: DominatorTreeAnalysis on store
; ANALYSIS: Running analysis: MemorySSAAnalysis on store
; ANALYSIS: Running pass: ExpandNarrowOopCast
; ANALYSIS-NOT: Running analysis: DominatorTreeAnalysis on store
; ANALYSIS: Running analysis: MemorySSAAnalysis on store
; ANALYSIS-NOT: Running analysis: DominatorTreeAnalysis on store
; MISSING-NOT: ModuleID
; MISSING: error: @store: missing @jeandle.encode_heap_oop
; MISSING-NOT: ModuleID
; GLOBAL: error: @encoded: cannot lower constant oop addrspacecast
; ALIAS: error: @alias: cannot lower constant oop addrspacecast
; RESIDUAL: error: @store: residual scalar oop addrspacecast before statepoints
; CALL: error: @invalid_call: invalid oop conversion call to @jeandle.decode_heap_oop
; DEFINITION: error: @store: expected inlineable phase-9 definition for @jeandle.encode_heap_oop

;--- missing.ll
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))
define ptr addrspace(3) @store(ptr addrspace(1) %v) "java-method"="0" "use-compressed-oops" {
  %n = addrspacecast ptr addrspace(1) %v to ptr addrspace(3)
  ret ptr addrspace(3) %n
}
!java-method-compilation = !{}

;--- global.ll
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))
@source = addrspace(1) global i8 0
@encoded = global ptr addrspace(3) addrspacecast (ptr addrspace(1) @source to ptr addrspace(3))
define void @method() "java-method"="0" "use-compressed-oops" {
  ret void
}
!java-method-compilation = !{}

;--- alias.ll
@source = addrspace(1) global i8 0
@alias = alias i8, addrspacecast (ptr addrspace(1) @source to ptr addrspace(3))
define void @method() "java-method"="0" "use-compressed-oops" {
  ret void
}
!java-method-compilation = !{}

;--- call.ll
define hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n) nounwind "lower-phase"="9" "gc-leaf-function" {
  %bits = ptrtoint ptr addrspace(3) %n to i32
  %wide = inttoptr i32 %bits to ptr addrspace(1)
  ret ptr addrspace(1) %wide
}
define ptr addrspace(1) @invalid_call(ptr addrspace(3) %v) "java-method"="0" "use-compressed-oops" {
  %r = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %v) [ "deopt"() ]
  ret ptr addrspace(1) %r
}
!java-method-compilation = !{}

;--- declaration.ll
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))
@llvm.used = appending global [1 x ptr] [ptr @jeandle.encode_heap_oop], section "llvm.metadata"
declare hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1)) nounwind "gc-leaf-function"
define ptr addrspace(3) @store(ptr addrspace(1) %v) "java-method"="0" "use-compressed-oops" {
  %n = addrspacecast ptr addrspace(1) %v to ptr addrspace(3)
  ret ptr addrspace(3) %n
}
!java-method-compilation = !{}

;--- unused.ll
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@llvm.used = appending global [2 x ptr] [ptr @jeandle.encode_heap_oop, ptr @jeandle.g1_pre_barrier_loaded_narrow], section "llvm.metadata"
declare hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1)) #0
declare hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3)) #0
declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))
define ptr addrspace(3) @literal() "java-method"="0" "use-compressed-oops" {
  %n = addrspacecast ptr addrspace(1) null to ptr addrspace(3)
  ret ptr addrspace(3) %n
}
attributes #0 = { nounwind "gc-leaf-function" "lower-phase"="9" }
!java-method-compilation = !{}

;--- wrong-phase.ll
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3)) nounwind "gc-leaf-function" "lower-phase"="0"
declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))
define ptr addrspace(1) @method(ptr addrspace(3) %n) "java-method"="0" "use-compressed-oops" {
  %w = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n)
  ret ptr addrspace(1) %w
}
!java-method-compilation = !{}

;--- inline-fail.ll
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@llvm.used = appending global [1 x ptr] [ptr @jeandle.encode_heap_oop], section "llvm.metadata"
declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))
define private hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) %v) noinline nounwind "gc-leaf-function" "lower-phase"="9" gc "statepoint-example" {
  %x = ptrtoint ptr addrspace(1) %v to i32
  %p = inttoptr i32 %x to ptr addrspace(3)
  ret ptr addrspace(3) %p
}
define ptr addrspace(3) @store(ptr addrspace(1) %v) "java-method"="0" "use-compressed-oops" gc "hotspotgc" {
  %n = addrspacecast ptr addrspace(1) %v to ptr addrspace(3)
  ret ptr addrspace(3) %n
}
!java-method-compilation = !{}

;--- recursive.ll
define private hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %n) nounwind "gc-leaf-function" "lower-phase"="9" {
  call hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %n)
  ret void
}
define void @store(ptr addrspace(3) %n) {
  call hotspotcc void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %n)
  ret void
}

; RUN: not opt -passes=expand-narrow-oop-cast -disable-output %t/vector.ll 2>&1 | FileCheck %s --check-prefix=VECTOR
; RUN: not opt -passes=verify-jeandle-oop-casts -disable-output %t/vector.ll 2>&1 | FileCheck %s --check-prefix=VECTOR
; VECTOR: error: @vector: unsupported vector oop addrspacecast

;--- vector.ll
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
!java-method-compilation = !{!0}
!0 = !{i1 true, i1 false}
define <2 x ptr addrspace(1)> @vector(<2 x ptr addrspace(3)> %v) "java-method"="0" gc "hotspotgc" {
  %wide = addrspacecast <2 x ptr addrspace(3)> %v to <2 x ptr addrspace(1)>
  ret <2 x ptr addrspace(1)> %wide
}
