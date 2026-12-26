; RUN: opt -S -verify-each -passes=java-op-length-folding %s | FileCheck %s

declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))

; Starting from %x, %z skips its edge back to %x. Both %z and %y return a
; length, but %y's apparent height of two is path dependent. Entering %y
; again at depth 14 must visit %x at depth 16 and exceed the budget.
; CHECK-LABEL: define i32 @cycle_budget(
; CHECK-NOT: @jeandle.arraylength
; CHECK: %deep = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
; CHECK-NEXT: %sum = add i32 8, %deep
define i32 @cycle_budget(i1 %again, i1 %p, i1 %q) {
entry:
  %a = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  br label %loop

loop:
  %x = phi ptr addrspace(1) [ %a, %entry ], [ %y, %loop ]
  %y = phi ptr addrspace(1) [ %a, %entry ], [ %z, %loop ]
  %z = select i1 %p, ptr addrspace(1) %x, ptr addrspace(1) %a
  br i1 %again, label %loop, label %exit

exit:
  %d1 = select i1 %q, ptr addrspace(1) %y, ptr addrspace(1) %a
  %d2 = select i1 %q, ptr addrspace(1) %d1, ptr addrspace(1) %a
  %d3 = select i1 %q, ptr addrspace(1) %d2, ptr addrspace(1) %a
  %d4 = select i1 %q, ptr addrspace(1) %d3, ptr addrspace(1) %a
  %d5 = select i1 %q, ptr addrspace(1) %d4, ptr addrspace(1) %a
  %d6 = select i1 %q, ptr addrspace(1) %d5, ptr addrspace(1) %a
  %d7 = select i1 %q, ptr addrspace(1) %d6, ptr addrspace(1) %a
  %d8 = select i1 %q, ptr addrspace(1) %d7, ptr addrspace(1) %a
  %d9 = select i1 %q, ptr addrspace(1) %d8, ptr addrspace(1) %a
  %d10 = select i1 %q, ptr addrspace(1) %d9, ptr addrspace(1) %a
  %d11 = select i1 %q, ptr addrspace(1) %d10, ptr addrspace(1) %a
  %d12 = select i1 %q, ptr addrspace(1) %d11, ptr addrspace(1) %a
  %d13 = select i1 %q, ptr addrspace(1) %d12, ptr addrspace(1) %a
  %short = select i1 %p, ptr addrspace(1) %x, ptr addrspace(1) %y
  %root = select i1 %p, ptr addrspace(1) %x, ptr addrspace(1) %d13
  %ok = call i32 @jeandle.arraylength(ptr addrspace(1) %short)
  %deep = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  %sum = add i32 %ok, %deep
  ret i32 %sum
}

; A self edge adds no length. A different allocation reachable through
; mutually recursive PHIs must still prevent the second fold.
; CHECK-LABEL: define i32 @loop_sources(
; CHECK-NOT: @jeandle.arraylength
; CHECK: %bad = call i32 @jeandle.arraylength(ptr addrspace(1) %mixed)
; CHECK-NEXT: %sum = add i32 8, %bad
define i32 @loop_sources(i1 %again, i1 %p, i1 %q) {
entry:
  %a = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %b = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 9, i32 52, i32 16, i32 1000, i1 false, i1 false)
  br label %loop

loop:
  %self = phi ptr addrspace(1) [ %a, %entry ], [ %self, %loop ]
  %x = phi ptr addrspace(1) [ %a, %entry ], [ %y, %loop ]
  %y = phi ptr addrspace(1) [ %b, %entry ], [ %x, %loop ]
  br i1 %again, label %loop, label %exit

exit:
  %left = select i1 %q, ptr addrspace(1) %a, ptr addrspace(1) %self
  %same = select i1 %p, ptr addrspace(1) %self, ptr addrspace(1) %left
  %mixed = select i1 %p, ptr addrspace(1) %same, ptr addrspace(1) %x
  %ok = call i32 @jeandle.arraylength(ptr addrspace(1) %same)
  %bad = call i32 @jeandle.arraylength(ptr addrspace(1) %mixed)
  %sum = add i32 %ok, %bad
  ret i32 %sum
}

!java-method-compilation = !{}
