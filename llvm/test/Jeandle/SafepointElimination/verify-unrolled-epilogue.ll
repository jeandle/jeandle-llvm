; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %s
; RUN: sed 's/%empty.m, %empty.n/%empty.m, false/' %s > %t.zero
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn %t.zero 2>&1 | FileCheck %s
; RUN: sed 's/%arg, 28/%arg, 29/' %s > %t.odd
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn %t.odd 2>&1 | FileCheck %s
; CHECK: loop with header 'body' in function 'postloop' has an uncovered backedge path

; On entry the trip count is at least four. Its multiple-of-four prefix
; governs the main loop. The nonzero guard dominates the enclosing loop.
define void @postloop(i32 noundef %arg, i32 noundef %other, ptr %out) "java-method" {
entry:
  %m = and i32 %other, 15
  %n = and i32 %arg, 31
  %empty.m = icmp eq i32 %m, 0
  %empty.n = icmp eq i32 %n, 0
  %empty = or i1 %empty.m, %empty.n
  br i1 %empty, label %exit, label %preheader
preheader:
  %last = add nsw i32 %n, -1
  %short = icmp ult i32 %last, 3
  %end = and i32 %arg, 28
  br label %outer
outer:
  %row = phi i32 [ 0, %preheader ], [ %row.next, %outer.latch ]
  br i1 %short, label %outer.latch, label %body
body:
  %iv = phi i32 [ 0, %outer ], [ %next, %latch ]
  store volatile i32 %iv, ptr %out
  %quit = load volatile i1, ptr %out
  br i1 %quit, label %exit, label %latch
latch:
  %next = add i32 %iv, 4
  %done = icmp eq i32 %next, %end
  br i1 %done, label %outer.latch, label %body
outer.latch:
  %row.next = add nuw nsw i32 %row, 1
  %finished = icmp eq i32 %row.next, %m
  br i1 %finished, label %exit, label %outer
exit: ret void
}
!java-method-compilation = !{}
