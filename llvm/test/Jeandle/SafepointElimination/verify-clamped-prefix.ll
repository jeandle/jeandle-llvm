; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/%n, 8/%n, 7/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/%adj, i32 1000/%adj, i32 7/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/%count, 1016/%count, 1017/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'body' in function 'prefix' has an uncovered backedge

; The unroll threshold tests the distance before clamping and widening.
; A zero or misaligned prefix would make the equality exit unreachable
; within the poll budget.
declare i32 @llvm.umin.i32(i32, i32)
declare i32 @llvm.umax.i32(i32, i32)

declare i32 @llvm.smax.i32(i32, i32)
declare hotspotcc void @jeandle.safepoint_poll()

define void @prefix(ptr %p) "java-method" {
entry:
  br label %outer
outer:
  %first = phi i32 [ 1, %entry ], [ %incr, %poll ]
  %neg = phi i32 [ 0, %entry ], [ %decr, %poll ]
  %field = load i32, ptr %p
  %limit.field = freeze i32 %field
  %end = call i32 @llvm.smax.i32(i32 %limit.field, i32 %first)
  %n = add i32 %end, %neg
  %adj = call i32 @llvm.umax.i32(i32 %n, i32 1)
  %batch = call i32 @llvm.umin.i32(i32 %adj, i32 1000)
  br label %check
check:
  %count = zext nneg i32 %batch to i64
  %short = icmp ult i32 %n, 8
  br i1 %short, label %exit, label %pre
pre:
  %limit = and i64 %count, 1016
  br label %body
body:
  %i = phi i64 [ 0, %pre ], [ %next, %body ]
  store volatile i64 %i, ptr %p
  %next = add i64 %i, 8
  %done = icmp eq i64 %next, %limit
  br i1 %done, label %poll, label %body
poll:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %first) ]
  %incr = add i32 %first, 1000
  %decr = add i32 %neg, -1000
  br label %outer
exit:
  ret void
}
!java-method-compilation = !{}
