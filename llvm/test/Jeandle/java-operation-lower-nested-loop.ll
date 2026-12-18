; RUN: opt -S -passes='java-operation-lower<phase=1>' -verify-each %s | FileCheck %s
; RUN: opt -S -passes='java-operation-lower<phase=1>,default<O3>' -verify-each %s | FileCheck %s

; Expand a loop through a second template inside the caller's outer loop.
; CHECK-LABEL: define void @caller(
; CHECK-NOT: call
; CHECK: store volatile i64
; CHECK-NOT: call
; CHECK: }
define internal void @scan(ptr %out, i64 %limit) "gc-leaf-function" "lower-phase"="1" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  store volatile i64 %i, ptr %out
  %next = add i64 %i, 1
  %again = icmp ne i64 %next, %limit
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

define internal void @wrapper(ptr %out, i64 %limit) "gc-leaf-function" "lower-phase"="1" {
  call void @scan(ptr %out, i64 %limit)
  ret void
}

define void @caller(ptr %out, i64 %n) "java-method" {
entry:
  br label %outer
outer:
  call void @wrapper(ptr %out, i64 %n)
  br label %outer
}

!java-method-compilation = !{}
