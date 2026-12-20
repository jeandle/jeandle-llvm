; REQUIRES: asserts
; RUN: opt -disable-output -passes=java-op-length-folding -verify-each -stats %s 2>&1 | FileCheck %s
; RUN: opt -disable-output -passes=java-op-length-folding -verify-each -stats %S/shared-cycles.ll 2>&1 | FileCheck %s --check-prefix=CYCLES --implicit-check-not="Number of array length cache hits"

; Each query expands root, left, right and the bottom merge exactly once.
; Two separate arraylength calls must each pay for their own first visit.
; CHECK-DAG: 8 jeandle-java-op-length-folding - Number of array length merge nodes expanded
; CHECK-DAG: 2 jeandle-java-op-length-folding - Number of array length cache hits

; The three cyclic queries expand 3, 5 and 3 merges respectively. None
; may hit the cache, even when a completed parent returned a known length.
; CYCLES: 11 jeandle-java-op-length-folding - Number of array length merge nodes expanded

declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))

define i32 @separate_queries(i1 %c, i1 %d) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %y = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %y
  %left = select i1 %d, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %right = select i1 %d, ptr addrspace(1) %y, ptr addrspace(1) %shared
  %root = select i1 %c, ptr addrspace(1) %left, ptr addrspace(1) %right
  %l1 = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  %l2 = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  %sum = add i32 %l1, %l2
  ret i32 %sum
}

!java-method-compilation = !{}
