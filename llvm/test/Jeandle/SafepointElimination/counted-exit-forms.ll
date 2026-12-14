; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning,jeandle-long-counted-loop,safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s --check-prefix=OFF
; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining<strip-mining>,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s --check-prefix=ON

declare hotspotcc void @jeandle.safepoint_poll()
declare i32 @llvm.umin.i32(i32, i32)

; With no positive batch budget each level is independently counted.
define void @nested(ptr %out) "java-method" {
; OFF-LABEL: @nested(
; OFF-NOT: safepoint_poll
; OFF: ret void
; ON-LABEL: @nested(
; ON: call hotspotcc void @jeandle.safepoint_poll()
entry:
  br label %outer
outer:
  %j = phi i32 [0, %entry], [%jn, %latch]
  br label %inner
inner:
  %i = phi i64 [0, %outer], [%in, %inner]
  store volatile i64 %i, ptr %out
  %in = add nuw nsw i64 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i64 %in)]
  %more = icmp ult i64 %in, 64
  br i1 %more, label %inner, label %latch
latch:
  %jn = add nuw nsw i32 %j, 1
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %jn)]
  %again = icmp ult i32 %jn, 64
  br i1 %again, label %outer, label %exit
exit:
  ret void
}

define void @reverse(i32 noundef %start, ptr %out) "java-method" {
; ON-LABEL: @reverse(
; ON: %inner.tick = phi i32
; ON: %next = add nsw i32 %i, -1
; ON: %inner.tick.next = add nuw nsw i32 %inner.tick, 1
; ON: %done = icmp eq i32 %inner.tick.next, %outer.batch.trips
; ON: %outer.batch.trips = call i32 @llvm.umax.i32
; ON: loop.outer.latch:
; ON: call hotspotcc void @jeandle.safepoint_poll()
entry:
  %empty = icmp slt i32 %start, 0
  br i1 %empty, label %exit, label %loop
loop:
  %i = phi i32 [%start, %entry], [%next, %loop]
  store volatile i32 %i, ptr %out
  %next = add nsw i32 %i, -1
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %next)]
  %done = icmp eq i32 %i, 0
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @short_down(i64 noundef %n, ptr %out) "java-method" {
; OFF-LABEL: @short_down(
; OFF-NOT: safepoint_poll
; OFF-NOT: .outer.latch
; OFF: ret void
; ON-LABEL: @short_down(
; ON: loop.outer.latch:
entry:
  %start = and i64 %n, 65535
  %empty = icmp eq i64 %start, 0
  br i1 %empty, label %exit, label %loop
loop:
  %i = phi i64 [%start, %entry], [%next, %loop]
  store volatile i64 %i, ptr %out
  %next = add nsw i64 %i, -1
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i64 %next)]
  %done = icmp samesign ult i64 %i, 2
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @long_down(i64 noundef %start, ptr %out) "java-method" {
; OFF-LABEL: @long_down(
; OFF: loop.outer.latch:
; OFF: call hotspotcc void @jeandle.safepoint_poll()
; ON-LABEL: @long_down(
; ON: %outer.inner.limit =
; ON: loop.outer.latch:
entry:
  %empty = icmp slt i64 %start, 101
  br i1 %empty, label %exit, label %loop
loop:
  %i = phi i64 [%start, %entry], [%next, %loop]
  store volatile i64 %i, ptr %out
  %next = add nsw i64 %i, -7
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i64 %next)]
  %done = icmp samesign ult i64 %i, 108
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @minimum(i32 noundef range(i32 0, 2147483647) %a, i32 noundef range(i32 0, 2147483647) %b, ptr %out) "java-method" {
; OFF-LABEL: @minimum(
; OFF-NOT: loop_limit
; OFF-NOT: safepoint_poll
; OFF: ret void
entry:
  %z = icmp eq i32 %a, 0
  br i1 %z, label %exit, label %check
check:
  %n = call i32 @llvm.umin.i32(i32 %a, i32 %b)
  %w = icmp eq i32 %b, 0
  br i1 %w, label %exit, label %loop
loop:
  %i = phi i32 [0, %check], [%next, %loop]
  store volatile i32 %i, ptr %out
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %next)]
  %again = icmp ne i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
!java-method-compilation = !{}

; A positive distance across signed zero still fits in the unsigned IV width.
; The strict unit stride reaches the exact batch endpoint, even in the tail.
define void @positive_range(i32 noundef %begin, i32 noundef %end, ptr %out) "java-method" {
; ON-LABEL: @positive_range(
; ON: %again = icmp ne i32 %next, %outer.inner.limit
; ON: %outer.batch.dist = sub i32 %end, %outer.iv
; ON: %outer.inner.limit = add nsw i32 %outer.iv, %outer.batch.trips
entry:
  %nonempty = icmp slt i32 %begin, %end
  br i1 %nonempty, label %loop, label %exit
loop:
  %i = phi i32 [%begin, %entry], [%next, %loop]
  store volatile i32 %i, ptr %out
  %next = add nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %next)]
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

; Shifting the comparison by -3 gives a representable bound, but the
; increment on the exiting iteration may still wrap. Preserve the old test.
define void @last_wrap(i32 noundef %begin, ptr %out) "java-method" {
; ON-LABEL: @last_wrap(
; ON-NOT: outer.
; ON: %next = add i32 %i, -3
; ON: call hotspotcc void @jeandle.safepoint_poll()
; ON: %again = icmp sgt i32 %i, -2147483645
entry:
  %nonempty = icmp sgt i32 %begin, -2147483648
  br i1 %nonempty, label %loop, label %exit
loop:
  %i = phi i32 [%begin, %entry], [%next, %loop]
  %next = add i32 %i, -3
  store volatile i32 %next, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %next)]
  %again = icmp sgt i32 %i, -2147483645
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

; Changing a shared comparison would also change the deoptimization state.
define void @shared(i32 noundef %begin) "java-method" {
; ON-LABEL: @shared(
; ON-NOT: outer.
; ON: %done = icmp eq i32 %i, 0
; ON: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i1 %done) ]
entry:
  %nonempty = icmp sge i32 %begin, 0
  br i1 %nonempty, label %loop, label %exit
loop:
  %i = phi i32 [%begin, %entry], [%next, %loop]
  %next = add nsw i32 %i, -1
  %done = icmp eq i32 %i, 0
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %next, i1 %done)]
  br i1 %done, label %exit, label %loop
exit:
  ret void
}
