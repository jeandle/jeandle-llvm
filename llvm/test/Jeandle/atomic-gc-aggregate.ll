; RUN: opt -passes='function(insert-gc-barriers),default<O3>,function(lower-atomic-oops),rewrite-statepoints-for-gc,verify' -S %s | FileCheck %s

; CHECK-LABEL: define ptr addrspace(1) @branch(
; CHECK: cmpxchg
; CHECK: inttoptr i64
; CHECK: cmpxchg
; CHECK: inttoptr i64
; CHECK-NOT: phi { ptr addrspace(1), i1 }
; CHECK: phi ptr addrspace(1)
; CHECK: gc.statepoint
; CHECK: gc.relocate
; CHECK: ret ptr addrspace(1)

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1)) #0
declare hotspotcc void @jeandle.pre_barrier_loaded(ptr addrspace(1)) #0
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1)) #0
define ptr addrspace(1) @branch(i1 %flag, ptr addrspace(1) %slot,
    ptr addrspace(1) %expected, ptr addrspace(1) %value) gc "hotspotgc" {
entry:
  br i1 %flag, label %left, label %right
left:
  %a = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) %expected,
       ptr addrspace(1) null seq_cst seq_cst, align 8
  %av = extractvalue {ptr addrspace(1), i1} %a, 0
  br label %exit
right:
  %b = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) %expected,
       ptr addrspace(1) %value acquire acquire, align 8
  %bv = extractvalue {ptr addrspace(1), i1} %b, 0
  br label %exit
exit:
  %v = phi ptr addrspace(1) [%av, %left], [%bv, %right]
  call void @safepoint()
  ret ptr addrspace(1) %v
}
declare void @safepoint()

attributes #0 = { nounwind "gc-leaf-function" "lower-phase"="9" }
!java-method-compilation = !{}
