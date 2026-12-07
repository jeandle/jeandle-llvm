; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes='loop-mssa(licm)' -S %s | FileCheck %s
; RUN: opt -verify-each -aa-pipeline=basic-aa -passes='loop-mssa(licm)' -S %s | FileCheck %s --check-prefix=BASE
;
; Counted-loop polls can disappear just before barrier insertion. O3 then has
; a load-hoisting opportunity that earlier high-tier cleanup could not take.
declare hotspotcc void @pre(ptr addrspace(1)) #0
declare hotspotcc void @post(ptr addrspace(1), ptr addrspace(1)) #0

; CHECK-LABEL: @counted_loop(
; CHECK: %count = load atomic i32
; CHECK: br label %loop
; CHECK: loop:
; CHECK-NOT: load atomic i32
; CHECK: call hotspotcc void @pre
; CHECK: store atomic ptr addrspace(1)
; CHECK: call hotspotcc void @post
; CHECK: br i1 %more, label %loop, label %exit
; BASE-LABEL: @counted_loop(
; BASE: loop:
; BASE: %count = load atomic i32
; BASE: call hotspotcc void @pre
define hotspotcc i32 @counted_loop(ptr addrspace(1) "java-klass"="1" %holder, ptr addrspace(1) %value, i32 %n) #1 {
entry:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  %slot = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %count = load atomic i32, ptr addrspace(1) %field unordered, align 4
  %added = add i32 %sum, %count
  call hotspotcc void @pre(ptr addrspace(1) %slot)
  store atomic ptr addrspace(1) %value, ptr addrspace(1) %slot unordered, align 8
  call hotspotcc void @post(ptr addrspace(1) %slot, ptr addrspace(1) %value)
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

attributes #0 = { nounwind "gc-leaf-function" "jeandle-java-heap-write"="none" }
attributes #1 = { "java-method"="1" }
