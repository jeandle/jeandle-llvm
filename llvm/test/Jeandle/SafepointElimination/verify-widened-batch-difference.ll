; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/%left, i32 2/%left, i32 3/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp ult i32 %end/icmp ule i32 %end/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: has an uncovered backedge

declare i32 @llvm.umin.i32(i32, i32)
declare hotspotcc void @jeandle.safepoint_poll()

; A widened unroll prologue consumes every iteration when the batch is
; shorter than the unroll factor. The main loop's zero-trip guard still
; needs a proof that end - base is positive.
define void @widened(ptr %p) "java-method" {
entry:
  br label %outer
outer:
  %base = phi i32 [ 0, %entry ], [ %end, %back ]
  %left = sub i32 1000, %base
  %chunk = call i32 @llvm.umin.i32(i32 %left, i32 2)
  %end = add i32 %base, %chunk
  %start = zext i32 %base to i64
  %stop = zext i32 %end to i64
  %count = sub i64 %stop, %start
  %last = add i64 %count, -1
  %rem = and i64 %count, 7
  %skip = icmp eq i64 %rem, 0
  br i1 %skip, label %test, label %prologue
prologue:
  %i = phi i64 [ %start, %outer ], [ %next, %prologue ]
  %t = phi i64 [ 0, %outer ], [ %inc, %prologue ]
  store volatile i64 %i, ptr %p
  %next = add i64 %i, 1
  %inc = add i64 %t, 1
  %done = icmp eq i64 %inc, %rem
  br i1 %done, label %test, label %prologue
test:
  %init = phi i64 [ %start, %outer ], [ %next, %prologue ]
  %short = icmp ult i64 %last, 7
  br i1 %short, label %latch, label %main
main:
  %j = phi i64 [ %init, %test ], [ %group, %main ]
  store volatile i64 %j, ptr %p
  %group = add i64 %j, 8
  %exit = icmp eq i64 %group, %stop
  br i1 %exit, label %latch, label %main
latch:
  %more = icmp ult i32 %end, 1000
  br i1 %more, label %back, label %return
back:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %end) ]
  br label %outer
return:
  ret void
}
!java-method-compilation = !{}
