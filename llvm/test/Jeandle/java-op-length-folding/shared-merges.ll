; RUN: opt -S -verify-each -passes=java-op-length-folding -jeandle-vm-callback-log=%S/../copy-specialization/Inputs/primitive-array-clone.cblog %s | FileCheck %s

declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare void @observe(ptr addrspace(1))

; The only use of %x is a shared zero-offset GEP. Only %a escapes. Both
; queries should fold and release the wrappers and the other allocations.
; CHECK-LABEL: define i32 @cleanup(
; CHECK-NEXT: %a = call ptr addrspace(1) @jeandle.new_array
; CHECK-NEXT: call void @observe(ptr addrspace(1) %a)
; CHECK-NEXT: %sum = add i32 8, 8
; CHECK-NEXT: ret i32 %sum
define i32 @cleanup(i1 %p, i1 %q, i1 %r, i1 %s) {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %b = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %c = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %x = select i1 %p, ptr addrspace(1) %a, ptr addrspace(1) %b
  %y = select i1 %q, ptr addrspace(1) %b, ptr addrspace(1) %c
  %wrap = getelementptr i8, ptr addrspace(1) %x, i64 0
  %left = select i1 %r, ptr addrspace(1) %wrap, ptr addrspace(1) %y
  %right = select i1 %s, ptr addrspace(1) %y, ptr addrspace(1) %wrap
  %root = select i1 %p, ptr addrspace(1) %left, ptr addrspace(1) %right
  call void @observe(ptr addrspace(1) %a)
  %l1 = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  %l2 = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  %sum = add i32 %l1, %l2
  ret i32 %sum
}

; Populate the cache via the first arm. The second arm must still validate
; its offset before consulting the normalized pointer, and visit bad leaves.
; CHECK-LABEL: define void @conflicts(
; CHECK: call i32 @jeandle.arraylength(ptr addrspace(1) %offset)
; CHECK-NEXT: call i32 @jeandle.arraylength(ptr addrspace(1) %variable)
; CHECK-NEXT: call i32 @jeandle.arraylength(ptr addrspace(1) %different)
; CHECK-NEXT: call i32 @jeandle.arraylength(ptr addrspace(1) %opaque)
; CHECK-NEXT: call i32 @jeandle.arraylength(ptr addrspace(1) %undefined)
; CHECK-NEXT: call i32 @jeandle.arraylength(ptr addrspace(1) %poisoned)
define void @conflicts(i1 %p, i1 %q, i1 %r, i64 %index, ptr addrspace(1) %arg) {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %b = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %c = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 9, i32 52, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %p, ptr addrspace(1) %a, ptr addrspace(1) %b
  %nz = getelementptr i8, ptr addrspace(1) %shared, i64 1
  %var = getelementptr i8, ptr addrspace(1) %shared, i64 %index
  %offset = select i1 %q, ptr addrspace(1) %shared, ptr addrspace(1) %nz
  %variable = select i1 %q, ptr addrspace(1) %shared, ptr addrspace(1) %var
  %bad = select i1 %q, ptr addrspace(1) %shared, ptr addrspace(1) %c
  %unknown = select i1 %q, ptr addrspace(1) %shared, ptr addrspace(1) %arg
  %u = select i1 %q, ptr addrspace(1) %shared, ptr addrspace(1) undef
  %v = select i1 %q, ptr addrspace(1) %shared, ptr addrspace(1) poison
  %different = select i1 %r, ptr addrspace(1) %shared, ptr addrspace(1) %bad
  %opaque = select i1 %r, ptr addrspace(1) %shared, ptr addrspace(1) %unknown
  %undefined = select i1 %r, ptr addrspace(1) %shared, ptr addrspace(1) %u
  %poisoned = select i1 %r, ptr addrspace(1) %shared, ptr addrspace(1) %v
  call i32 @jeandle.arraylength(ptr addrspace(1) %offset)
  call i32 @jeandle.arraylength(ptr addrspace(1) %variable)
  call i32 @jeandle.arraylength(ptr addrspace(1) %different)
  call i32 @jeandle.arraylength(ptr addrspace(1) %opaque)
  call i32 @jeandle.arraylength(ptr addrspace(1) %undefined)
  call i32 @jeandle.arraylength(ptr addrspace(1) %poisoned)
  ret void
}

!java-method-compilation = !{}
