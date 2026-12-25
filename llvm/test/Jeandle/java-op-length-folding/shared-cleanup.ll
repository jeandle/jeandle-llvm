; RUN: opt -S -verify-each -passes=java-op-length-folding -jeandle-vm-callback-log=%S/../copy-specialization/Inputs/primitive-array-clone.cblog %s | FileCheck %s

; Only %live remains observable. Both the dead allocation and the shared
; pointer wrappers become removable after replacing this arraylength.
declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare void @observe(ptr addrspace(1))

; CHECK-LABEL: define i32 @mixed_liveness(
; CHECK-NOT: @jeandle.new_array
; CHECK: %live = call ptr addrspace(1) @jeandle.new_array
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: select
; CHECK-NOT: freeze
; CHECK: call void @observe(ptr addrspace(1) %live)
; CHECK-NEXT: ret i32 7
define i32 @mixed_liveness(i1 %c) {
  %dead = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %live = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %id = freeze ptr addrspace(1) %dead
  %shared = select i1 %c, ptr addrspace(1) %id, ptr addrspace(1) %live
  %root = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %shared
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  call void @observe(ptr addrspace(1) %live)
  ret i32 %length
}

!java-method-compilation = !{}
