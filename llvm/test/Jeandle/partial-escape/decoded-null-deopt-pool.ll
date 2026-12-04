; RUN: opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform" %s | FileCheck %s
;
; A later PEA round must retain decoded compressed nulls in an existing
; descriptor and expression stack while adding a newly virtualized object.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1) nounwind
declare void @safepoint()

define void @decoded_null_pool(i32 %value) gc "hotspotgc" {
entry:
  %object = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false)
  %field = getelementptr inbounds i8, ptr addrspace(1) %object, i64 8
  store atomic i32 %value, ptr addrspace(1) %field unordered, align 4
  call void @safepoint() [ "deopt"(i32 7, i32 7,
    i64 30065033228, i64 4096, i32 1,
      i64 51539607564, ptr addrspace(1) addrspacecast (ptr addrspace(3) null to ptr addrspace(1)),
    i64 30065295372, i32 7,
    i64 4294967308, ptr addrspace(1) %object,
    i64 65548, ptr addrspace(1) addrspacecast (ptr addrspace(3) null to ptr addrspace(1))) ]
  ret void
}

; CHECK-LABEL: define void @decoded_null_pool(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: store
; CHECK: call void @safepoint() [ "deopt"(i32 7, i32 7, i64 262156, i64 4096, i32 1, i64 51539607564, ptr addrspace(1) addrspacecast (ptr addrspace(3) null to ptr addrspace(1)), i64 4295229452, i64 5, i32 1, i64 34359738378, i32 %value, i64 524300, i32 0, i64 4295491596, i32 1, i64 65548, ptr addrspace(1) addrspacecast (ptr addrspace(3) null to ptr addrspace(1))) ]{{$}}
; CHECK-NEXT: ret void

!java-method-compilation = !{}
