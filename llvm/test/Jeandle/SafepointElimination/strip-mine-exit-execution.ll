; REQUIRES: native
; RUN: opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -S %s -o %t
; RUN: FileCheck %s < %t
; RUN: lli %t
; RUN: opt -verify-each -passes='java-operation-lower<phase=1>,default<O3>' -S %t -o %t.o3
; RUN: lli %t.o3

; Record the number of completed source iterations at each poll. An early
; exit must report its own state, even on the first iteration of a new batch.
@current = global i32 0
@trace = global i64 0

define hotspotcc void @jeandle.safepoint_poll() "lower-phase"="1" {
  %iv = load volatile i32, ptr @current
  %n = zext i32 %iv to i64
  %t = load volatile i64, ptr @trace
  %shift = mul i64 %t, 10000
  %new = add i64 %shift, %n
  store volatile i64 %new, ptr @trace
  ret void
}

; CHECK-LABEL: define i32 @run(
; CHECK: br i1 %early, label %return.loopexit, label %body
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 23, i32 %answer) ]
; CHECK: br i1 %outer.cond, label %loop.outer.poll, label %return.loopexit
; CHECK: loop.outer.poll:
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() #{{[0-9]+}} [ "deopt"(i32 19, i32 %outer.iv.next) ]
define i32 @run(i32 noundef %limit, i32 noundef %stop) "java-method" {
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %loop, label %return
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %body ]
  %early = icmp eq i32 %iv, %stop
  br i1 %early, label %return, label %body
body:
  %next = add nuw nsw i32 %iv, 1
  store volatile i32 %next, ptr @current
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 19, i32 %next) ]
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %return
return:
  %answer = phi i32 [ 0, %entry ], [ %iv, %loop ], [ %next, %body ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 23, i32 %answer) ]
  ret i32 %answer
}

; Seed the trace with 1 so a poll at zero is observable.
define i1 @check(i32 %limit, i32 %stop, i32 %expected, i64 %polls) {
  store volatile i32 0, ptr @current
  store volatile i64 1, ptr @trace
  %result = call i32 @run(i32 %limit, i32 %stop)
  %actual = load volatile i64, ptr @trace
  %wrong = icmp ne i32 %result, %expected
  %miss = icmp ne i64 %actual, %polls
  %bad = or i1 %miss, %wrong
  ret i1 %bad
}

define i32 @main() {
  %a = call i1 @check(i32 0, i32 -1, i32 0, i64 10000)
  %b = call i1 @check(i32 999, i32 -1, i32 999, i64 10999)
  %c = call i1 @check(i32 1000, i32 -1, i32 1000, i64 11000)
  %d = call i1 @check(i32 1001, i32 -1, i32 1001, i64 110001001)
  %e = call i1 @check(i32 2048, i32 -1, i32 2048, i64 1100020002048)
  %f = call i1 @check(i32 2048, i32 0, i32 0, i64 10000)
  %g = call i1 @check(i32 2048, i32 1000, i32 1000, i64 110001000)
  %h = call i1 @check(i32 2048, i32 1001, i32 1001, i64 110001001)
  %ab = or i1 %a, %b
  %cd = or i1 %c, %d
  %ef = or i1 %e, %f
  %gh = or i1 %g, %h
  %abcd = or i1 %ab, %cd
  %efgh = or i1 %ef, %gh
  %bad = or i1 %abcd, %efgh
  %status = zext i1 %bad to i32
  ret i32 %status
}

!java-method-compilation = !{}
