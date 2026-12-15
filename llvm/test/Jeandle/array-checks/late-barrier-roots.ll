; RUN: opt -verify-each -passes='java-operation-deletion<after-inline>,globaldce' -S %s | FileCheck %s --check-prefix=EARLY
; RUN: opt -verify-each -passes='java-operation-deletion<before-o3>,globaldce' -S %s | FileCheck %s --implicit-check-not=@jeandle.post_barrier --implicit-check-not=@jeandle.card_table_barrier --implicit-check-not=@llvm.compiler.used
; RUN: opt -verify-each -passes='java-operation-deletion<before-o3>,default<O3>,java-operation-lower<phase=9>,java-operation-deletion' -S %s | FileCheck %s --check-prefix=LATE --implicit-check-not=@jeandle.

; Parsing and barrier insertion still need all exported template roots.
; The SATB call and its dependency survive until the final lowering.
; EARLY: @llvm.used = {{.*}}@jeandle.post_barrier
; EARLY: @llvm.compiler.used = {{.*}}@jeandle.g1_pre_barrier_loaded_narrow
; EARLY: define private void @jeandle.card_table_barrier
; CHECK: @llvm.used = {{.*}}[2 x ptr] [ptr @jeandle.decode_heap_oop, ptr @jeandle.encode_heap_oop]
; CHECK: define private void @jeandle.pre_barrier(
; CHECK: call void @jeandle.g1_pre_barrier(
; CHECK: define private void @jeandle.g1_pre_barrier(
; CHECK: define private void @jeandle.g1_pre_barrier_loaded_narrow(
; CHECK: define private ptr addrspace(1) @jeandle.decode_heap_oop
; CHECK: define private ptr addrspace(3) @jeandle.encode_heap_oop
; CHECK: define void @store(
; CHECK: call void @jeandle.pre_barrier(
; CHECK: call void @jeandle.g1_pre_barrier_loaded_narrow(
; LATE-LABEL: define void @store(
; LATE: call void @enqueue(
; LATE: call void @enqueue_narrow(

@llvm.used = appending global [6 x ptr] [ptr @jeandle.post_barrier, ptr @jeandle.card_table_barrier, ptr @jeandle.pre_barrier, ptr @jeandle.g1_pre_barrier, ptr @jeandle.decode_heap_oop, ptr @jeandle.encode_heap_oop], section "llvm.metadata"
@llvm.compiler.used = appending global [1 x ptr] [ptr @jeandle.g1_pre_barrier_loaded_narrow], section "llvm.metadata"

declare void @enqueue(ptr addrspace(1))
declare void @enqueue_narrow(ptr addrspace(3))

define private void @jeandle.post_barrier() #0 {
  call void @jeandle.card_table_barrier()
  ret void
}
define private void @jeandle.card_table_barrier() #0 { ret void }
define private void @jeandle.pre_barrier(ptr addrspace(1) %a) #0 {
  call void @jeandle.g1_pre_barrier(ptr addrspace(1) %a)
  ret void
}
define private void @jeandle.g1_pre_barrier(ptr addrspace(1) %a) #0 {
  call void @enqueue(ptr addrspace(1) %a)
  ret void
}
define private void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %old) #0 {
  call void @enqueue_narrow(ptr addrspace(3) %old)
  ret void
}
define private ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %a) #0 { ret ptr addrspace(1) null }
define private ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) %a) #0 { ret ptr addrspace(3) null }
define void @store(ptr addrspace(1) %a, ptr addrspace(3) %old) "java-method" {
  call void @jeandle.pre_barrier(ptr addrspace(1) %a)
  call void @jeandle.g1_pre_barrier_loaded_narrow(ptr addrspace(3) %old)
  ret void
}

attributes #0 = { noinline "lower-phase"="9" }
!java-method-compilation = !{}
