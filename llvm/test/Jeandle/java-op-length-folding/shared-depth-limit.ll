; RUN: opt -S -passes=java-op-length-folding -verify-each %s | FileCheck %s

; The share is at depth 15 for %at_limit (allocations at depth 16), but
; at depth 16 through the long arm of either outer select. Swapping arms
; must neither spend another path's budget nor recover an exhausted one.
declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))

; CHECK-LABEL: define i32 @boundary(
; CHECK-NOT: %at_limit = call
; CHECK: %short_first = call i32 @jeandle.arraylength(ptr addrspace(1) %short_arm)
; CHECK: %long_first = call i32 @jeandle.arraylength(ptr addrspace(1) %long_arm)
; CHECK: %sum = add i32 7, %short_first
define i32 @boundary(i1 %c) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %y = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %y
  %d1 = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %d2 = select i1 %c, ptr addrspace(1) %d1, ptr addrspace(1) %x
  %d3 = select i1 %c, ptr addrspace(1) %d2, ptr addrspace(1) %x
  %d4 = select i1 %c, ptr addrspace(1) %d3, ptr addrspace(1) %x
  %d5 = select i1 %c, ptr addrspace(1) %d4, ptr addrspace(1) %x
  %d6 = select i1 %c, ptr addrspace(1) %d5, ptr addrspace(1) %x
  %d7 = select i1 %c, ptr addrspace(1) %d6, ptr addrspace(1) %x
  %d8 = select i1 %c, ptr addrspace(1) %d7, ptr addrspace(1) %x
  %d9 = select i1 %c, ptr addrspace(1) %d8, ptr addrspace(1) %x
  %d10 = select i1 %c, ptr addrspace(1) %d9, ptr addrspace(1) %x
  %d11 = select i1 %c, ptr addrspace(1) %d10, ptr addrspace(1) %x
  %d12 = select i1 %c, ptr addrspace(1) %d11, ptr addrspace(1) %x
  %d13 = select i1 %c, ptr addrspace(1) %d12, ptr addrspace(1) %x
  %d14 = select i1 %c, ptr addrspace(1) %d13, ptr addrspace(1) %x
  %d15 = select i1 %c, ptr addrspace(1) %d14, ptr addrspace(1) %x
  %short_arm = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %d15
  %long_arm = select i1 %c, ptr addrspace(1) %d15, ptr addrspace(1) %shared
  %at_limit = call i32 @jeandle.arraylength(ptr addrspace(1) %d15)
  %short_first = call i32 @jeandle.arraylength(ptr addrspace(1) %short_arm)
  %long_first = call i32 @jeandle.arraylength(ptr addrspace(1) %long_arm)
  %sum = add i32 %at_limit, %short_first
  %result = add i32 %sum, %long_first
  ret i32 %result
}

!java-method-compilation = !{}
