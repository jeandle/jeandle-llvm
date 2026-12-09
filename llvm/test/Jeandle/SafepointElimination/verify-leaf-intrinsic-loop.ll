; RUN: opt -passes='java-operation-lower<phase=1>,function(verify<jeandle-lowered-safepoint-coverage>)' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -verify-each -disable-output %s 2>&1 | FileCheck %s --implicit-check-not="in function 'bounded'"
; CHECK: in function 'unknown_bound' has an uncovered backedge
; CHECK: in function 'ordinary_long' has an uncovered backedge

; Lowering introduces this native loop after Java poll placement. Its bound
; becomes visible when it is inlined into each caller.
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

define void @bounded(ptr %out) "java-method" {
  call void @scan(ptr %out, i64 64)
  ret void
}

define void @unknown_bound(ptr %out, i64 %n) "java-method" {
  call void @scan(ptr %out, i64 %n)
  ret void
}

define void @ordinary_long(ptr %out) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  store volatile i64 %i, ptr %out
  %next = add i64 %i, 1
  %again = icmp ne i64 %next, 64
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

!java-method-compilation = !{}
