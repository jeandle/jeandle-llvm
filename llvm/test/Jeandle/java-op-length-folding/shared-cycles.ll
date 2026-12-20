; RUN: opt -S -passes=java-op-length-folding -verify-each %s | FileCheck %s

; A repeated use of a loop merge must not cache an answer that depended on
; skipping a self-edge or on a temporary back-edge result in a descendant.
declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))

; CHECK-LABEL: define i32 @self(
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32 7
define i32 @self(i1 %exit) {
entry:
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  br label %loop
loop:
  %p = phi ptr addrspace(1) [ %x, %entry ], [ %p, %loop ]
  br i1 %exit, label %done, label %loop
done:
  %query = select i1 %exit, ptr addrspace(1) %p, ptr addrspace(1) %p
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %query)
  ret i32 %length
}

; CHECK-LABEL: define i32 @mutual(
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32 7
define i32 @mutual(i1 %path, i1 %exit) {
entry:
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %y = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  br i1 %path, label %head, label %back
head:
  %p = phi ptr addrspace(1) [ %x, %entry ], [ %other, %back ]
  br i1 %exit, label %done, label %back
back:
  %other = phi ptr addrspace(1) [ %p, %head ], [ %y, %entry ]
  br label %head
done:
  %query = select i1 %exit, ptr addrspace(1) %p, ptr addrspace(1) %p
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %query)
  ret i32 %length
}

; CHECK-LABEL: define i32 @hidden_conflict(
; CHECK: %length = call i32 @jeandle.arraylength(ptr addrspace(1) %query)
; CHECK: ret i32 %length
define i32 @hidden_conflict(i1 %path, i1 %exit) {
entry:
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %y = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  br i1 %path, label %head, label %back
head:
  %p = phi ptr addrspace(1) [ %x, %entry ], [ %other, %back ]
  br i1 %exit, label %done, label %back
back:
  %other = phi ptr addrspace(1) [ %p, %head ], [ %y, %entry ]
  br label %head
done:
  %query = select i1 %exit, ptr addrspace(1) %p, ptr addrspace(1) %p
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %query)
  ret i32 %length
}

!java-method-compilation = !{}
