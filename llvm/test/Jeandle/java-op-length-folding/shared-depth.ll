; RUN: opt -S -verify-each -passes=java-op-length-folding %s | FileCheck %s

declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))

; The longest path through %shared costs two edges. Its shorter incoming
; comes last. A hit through %wrap must account for the full height as well.
; %d13 and %d14 cost 15 and 16 edges respectively, before the final select.
; Check both orders and query %shared again after the over-budget queries.
; CHECK-LABEL: define i32 @budget(
; CHECK-NOT: @jeandle.arraylength
; CHECK: %over = call i32 @jeandle.arraylength(ptr addrspace(1) %shallow_first)
; CHECK-NEXT: %rev = call i32 @jeandle.arraylength(ptr addrspace(1) %deep_first)
; CHECK-NEXT: %sum = add i32 %n, %n
; CHECK-NEXT: %rest = add i32 %over, %rev
; CHECK-NEXT: %all = add i32 %sum, %rest
; CHECK-NEXT: %result = add i32 %all, %n
define i32 @budget(i32 %n, i1 %p, i1 %q, i1 %r) {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 %n, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %b = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 %n, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %leaf = select i1 %p, ptr addrspace(1) %a, ptr addrspace(1) %b
  %shared = select i1 %q, ptr addrspace(1) %leaf, ptr addrspace(1) %b
  %wrap = freeze ptr addrspace(1) %shared
  %d1 = select i1 %r, ptr addrspace(1) %wrap, ptr addrspace(1) %a
  %d2 = select i1 %r, ptr addrspace(1) %d1, ptr addrspace(1) %a
  %d3 = select i1 %r, ptr addrspace(1) %d2, ptr addrspace(1) %a
  %d4 = select i1 %r, ptr addrspace(1) %d3, ptr addrspace(1) %a
  %d5 = select i1 %r, ptr addrspace(1) %d4, ptr addrspace(1) %a
  %d6 = select i1 %r, ptr addrspace(1) %d5, ptr addrspace(1) %a
  %d7 = select i1 %r, ptr addrspace(1) %d6, ptr addrspace(1) %a
  %d8 = select i1 %r, ptr addrspace(1) %d7, ptr addrspace(1) %a
  %d9 = select i1 %r, ptr addrspace(1) %d8, ptr addrspace(1) %a
  %d10 = select i1 %r, ptr addrspace(1) %d9, ptr addrspace(1) %a
  %d11 = select i1 %r, ptr addrspace(1) %d10, ptr addrspace(1) %a
  %d12 = select i1 %r, ptr addrspace(1) %d11, ptr addrspace(1) %a
  %d13 = select i1 %r, ptr addrspace(1) %d12, ptr addrspace(1) %a
  %d14 = select i1 %r, ptr addrspace(1) %d13, ptr addrspace(1) %a
  %exact = select i1 %p, ptr addrspace(1) %shared, ptr addrspace(1) %d13
  %reverse = select i1 %p, ptr addrspace(1) %d13, ptr addrspace(1) %shared
  %shallow_first = select i1 %p, ptr addrspace(1) %shared, ptr addrspace(1) %d14
  %deep_first = select i1 %p, ptr addrspace(1) %d14, ptr addrspace(1) %shared
  %ok = call i32 @jeandle.arraylength(ptr addrspace(1) %exact)
  %back = call i32 @jeandle.arraylength(ptr addrspace(1) %reverse)
  %over = call i32 @jeandle.arraylength(ptr addrspace(1) %shallow_first)
  %rev = call i32 @jeandle.arraylength(ptr addrspace(1) %deep_first)
  %last = call i32 @jeandle.arraylength(ptr addrspace(1) %shared)
  %sum = add i32 %ok, %back
  %rest = add i32 %over, %rev
  %all = add i32 %sum, %rest
  %result = add i32 %all, %last
  ret i32 %result
}

!java-method-compilation = !{}
