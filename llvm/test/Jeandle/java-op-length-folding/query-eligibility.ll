; RUN: opt -S -verify-each -passes=java-op-length-folding -jeandle-vm-callback-log=%S/../copy-specialization/Inputs/primitive-array-clone.cblog %s | FileCheck %s

declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))

; A skipped query must leave no speculative projection behind.
; CHECK-LABEL: @bundled(
; CHECK-NOT: allocation.property
; CHECK: %len = call i32 @jeandle.arraylength(ptr addrspace(1) %array) [ "deopt"(i32 7) ]
; CHECK-NEXT: ret i32 %len
define i32 @bundled(i1 %flag) {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 4, i32 32, i32 16, i32 1000, i1 false, i1 false)
  %b = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %array = select i1 %flag, ptr addrspace(1) %a, ptr addrspace(1) %b
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %array) [ "deopt"(i32 7) ]
  ret i32 %len
}

; The first use is ineligible. Later users share the projection and the
; bundled query still needs the original receiver.
; CHECK-LABEL: @mixed(
; CHECK: [[LEN:%.*]] = select i1 %flag, i32 4, i32 8
; CHECK-NEXT: %array = select
; CHECK-NEXT: %state = call i32 @jeandle.arraylength(ptr addrspace(1) %array) [ "deopt"(i32 9) ]
; CHECK-NEXT: %sum = add i32 [[LEN]], [[LEN]]
; CHECK-NEXT: ret i32 %sum
define i32 @mixed(i1 %flag) {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 4, i32 32, i32 16, i32 1000, i1 false, i1 false)
  %b = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %array = select i1 %flag, ptr addrspace(1) %a, ptr addrspace(1) %b
  %state = call i32 @jeandle.arraylength(ptr addrspace(1) %array) [ "deopt"(i32 9) ]
  %l = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %r = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %sum = add i32 %l, %r
  ret i32 %sum
}

; Both allocations become dead only after replacing both queries.
; CHECK-LABEL: @repeated(
; CHECK-NOT: @jeandle.new_array
; CHECK: [[LEN:%.*]] = select i1 %flag, i32 4, i32 8
; CHECK-NEXT: %sum = add i32 [[LEN]], [[LEN]]
; CHECK-NEXT: ret i32 %sum
define i32 @repeated(i1 %flag) {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 4, i32 32, i32 16, i32 1000, i1 false, i1 false)
  %b = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 103 to ptr), i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %array = select i1 %flag, ptr addrspace(1) %a, ptr addrspace(1) %b
  %l = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %r = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %sum = add i32 %l, %r
  ret i32 %sum
}

; Dominance is vacuous in unreachable blocks. In particular, %len must
; never be replaced by itself through %a's length operand.
; CHECK-LABEL: @dead_cycle(
; CHECK: dead:
; CHECK-NEXT: %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
; CHECK-NEXT: %a = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 %len,
; CHECK-NEXT: ret i32 %len
define i32 @dead_cycle() {
entry:
  ret i32 0
dead:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %a = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 %len, i32 32, i32 16, i32 1000, i1 false, i1 false)
  ret i32 %len
}

!java-method-compilation = !{}
