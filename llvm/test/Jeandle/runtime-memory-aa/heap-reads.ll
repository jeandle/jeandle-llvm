; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes=dse -S %s | FileCheck %s
; RUN: opt -verify-each -aa-pipeline=jeandle-runtime-memory-aa -passes=aa-eval -print-all-alias-modref-info -disable-output %s 2>&1 | FileCheck %s --check-prefix=AA
;
; Both SATB filtering and synchronous G1 card refinement may inspect heap
; storage. Returning Ref (never NoModRef) keeps the overwritten stores alive.
declare hotspotcc void @pre(ptr addrspace(1)) #0
declare hotspotcc void @post(ptr addrspace(1), ptr addrspace(1)) #0

; CHECK-LABEL: @observed_stores(
; CHECK: store i32 1
; CHECK: call hotspotcc void @pre
; CHECK: store i32 2
; CHECK: call hotspotcc void @post
; CHECK: store i32 3
; AA: Function: observed_stores
; AA-DAG: Just Ref:  Ptr: i32* %field <-> {{.*}}@pre
; AA-DAG: Just Ref:  Ptr: i32* %field <-> {{.*}}@post
; AA-DAG: Both ModRef: {{.*}}@pre{{.*}} <-> {{.*}}@post
; AA-DAG: Both ModRef: {{.*}}@post{{.*}} <-> {{.*}}@pre
define hotspotcc void @observed_stores(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  store i32 1, ptr addrspace(1) %field, align 4
  call hotspotcc void @pre(ptr addrspace(1) %holder)
  store i32 2, ptr addrspace(1) %field, align 4
  call hotspotcc void @post(ptr addrspace(1) %holder, ptr addrspace(1) %holder)
  store i32 3, ptr addrspace(1) %field, align 4
  ret void
}

attributes #0 = { nounwind "gc-leaf-function" "jeandle-java-heap-write"="none" }
attributes #1 = { "java-method"="1" }
