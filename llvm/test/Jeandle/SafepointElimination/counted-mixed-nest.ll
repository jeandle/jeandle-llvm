; RUN: opt -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -S %s | FileCheck %s
; RUN: sed '/^  call .*safepoint_poll/d' %s | opt -passes='verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD
; RUN: sed 's/icmp eq i64 %next, 20/icmp eq i64 %next, 256/' %s | opt -passes='safepoint-poll-elimination' -jeandle-loop-strip-mining-iter=0 -S | FileCheck %s --check-prefix=LARGE
; RUN: sed 's/icmp eq i32 %inc, 20/icmp eq i32 %inc, 1000000/' %s | opt -passes='safepoint-poll-elimination' -jeandle-loop-strip-mining-iter=0 -S | FileCheck %s --check-prefix=LARGE
; LARGE-LABEL: @short_mixed(
; LARGE-NOT: call hotspotcc void @jeandle.safepoint_poll
; LARGE: latch:
; LARGE: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
; BAD: loop with header 'outer' in function 'mixed' has an uncovered backedge
; BAD: loop with header 'outer' in function 'int_tree' has an uncovered backedge
; BAD-NOT: SafepointCoverageVerifier:

declare hotspotcc void @jeandle.safepoint_poll()

; The long induction is bounded independently. The product of both
; trip counts is unknown, and there is a path around the inner loop.
define void @mixed(i32 noundef %n, i1 %skip) "java-method" {
; CHECK-LABEL: @mixed(
; CHECK: inner:
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
; CHECK: ret void
entry:
  %limit = zext i32 %n to i64
  %entered = icmp sgt i32 %n, 0
  br i1 %entered, label %outer, label %exit
outer:
  %i = phi i32 [0, %entry], [%inc, %latch]
  br i1 %skip, label %latch, label %inner
inner:
  %j = phi i64 [0, %outer], [%next, %inner]
  %next = add nuw nsw i64 %j, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %done = icmp eq i64 %next, %limit
  br i1 %done, label %latch, label %inner
latch:
  %inc = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
  %end = icmp eq i32 %inc, %n
  br i1 %end, label %exit, label %outer
exit:
  ret void
}

define void @short_mixed() "java-method" {
; CHECK-LABEL: @short_mixed(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void
entry:
  br label %outer
outer:
  %i = phi i32 [0, %entry], [%inc, %latch]
  br label %inner
inner:
  %j = phi i64 [0, %outer], [%next, %inner]
  %next = add nuw nsw i64 %j, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %done = icmp eq i64 %next, 20
  br i1 %done, label %latch, label %inner
latch:
  %inc = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
  %end = icmp eq i32 %inc, 20
  br i1 %end, label %exit, label %outer
exit:
  ret void
}

define void @int_tree(i32 noundef %n) "java-method" {
; CHECK-LABEL: @int_tree(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
; CHECK: ret void
entry:
  br label %outer
outer:
  %i = phi i32 [0, %entry], [%inc, %latch]
  br label %inner
inner:
  %j = phi i32 [0, %outer], [%next, %inner]
  %next = add nuw nsw i32 %j, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %inner, label %latch
latch:
  %inc = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
  %repeat = icmp slt i32 %inc, %n
  br i1 %repeat, label %outer, label %exit
exit:
  ret void
}

!java-method-compilation = !{}
