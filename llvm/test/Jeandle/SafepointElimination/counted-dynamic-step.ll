; RUN: opt -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -S %s | FileCheck %s
; RUN: opt -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1 -jeandle-verify-safepoint-coverage=fatal -S %s | FileCheck %s --check-prefix=ONE
; RUN: opt -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning,safepoint-poll-elimination<early>,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -verify-each -S %s | FileCheck %s --check-prefix=GUARD

declare hotspotcc void @jeandle.safepoint_poll()

define void @ascending(i32 noundef %s) "java-method" {
; GUARD-LABEL: @ascending(
; GUARD-NOT: loop_limit
; GUARD-NOT: call hotspotcc void @jeandle.safepoint_poll
; GUARD: ret void
; CHECK-LABEL: @ascending(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void
; ONE-LABEL: @ascending(
; ONE: call hotspotcc void @jeandle.safepoint_poll
entry:
  %low = and i32 %s, 7
  %step = add nuw nsw i32 %low, 1
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %next = add i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp samesign ugt i32 %next, 9999
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @descending(i32 noundef %s) "java-method" {
; CHECK-LABEL: @descending(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void
; ONE-LABEL: @descending(
; ONE: call hotspotcc void @jeandle.safepoint_poll
entry:
  %low = and i32 %s, 7
  %step = xor i32 %low, -1
  br label %loop
loop:
  %i = phi i32 [9999, %entry], [%next, %loop]
  %next = add nsw i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp slt i32 %next, 0
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @sub_step(i32 noundef range(i32 1, 9) %step) "java-method" {
; CHECK-LABEL: @sub_step(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: ret void
entry:
  br label %loop
loop:
  %i = phi i32 [9999, %entry], [%next, %loop]
  %next = sub i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp slt i32 %next, 0
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @zero_possible(i32 noundef %s) "java-method" {
; CHECK-LABEL: @zero_possible(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  %step = and i32 %s, 7
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %next = add nsw i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, 10000
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @overshoot(i32 noundef range(i32 1, 9) %step) "java-method" {
; GUARD-LABEL: @overshoot(
; GUARD-NOT: loop_limit
; GUARD: call hotspotcc void @jeandle.safepoint_poll
; CHECK-LABEL: @overshoot(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %next = add i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, 2147483641
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @unreachable_equality(i32 noundef range(i32 1, 9) %step) "java-method" {
; CHECK-LABEL: @unreachable_equality(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %loop
loop:
  %i = phi i32 [9999, %entry], [%next, %loop]
  %next = sub i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp ne i32 %next, 0
  br i1 %more, label %loop, label %exit
exit:
  ret void
}



; A guard can establish the stride direction only on the safe copy.
; Its last update is known not to wrap, even for a large runtime step.
define i32 @guarded_step(i32 noundef %step, i32 noundef %n, ptr %a, i1 %inbounds) "java-method" {
; CHECK-LABEL: @guarded_step(
; CHECK: fast:
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: slow:
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; ONE-LABEL: @guarded_step(
; ONE: fast:
; ONE: call hotspotcc void @jeandle.safepoint_poll
entry:
  %positive = icmp sgt i32 %step, 0
  %max = sub i32 2147483647, %step
  %nowrap = icmp sle i32 %n, %max
  %ok = and i1 %positive, %nowrap
  %safe = and i1 %ok, %inbounds
  br i1 %safe, label %preheader, label %slow
preheader:
  br label %fast
fast:
  %i = phi i32 [0, %preheader], [%next, %fast]
  %value = phi i32 [0, %preheader], [%sum, %fast]
  %index = zext nneg i32 %i to i64
  %ptr = getelementptr i32, ptr %a, i64 %index
  %elem = load atomic i32, ptr %ptr unordered, align 4
  %sum = add i32 %value, %elem
  %next = add nuw nsw i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %fast, label %exit
slow:
  %j = phi i32 [0, %entry], [%inc, %slow]
  %inc = add i32 %j, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
  %repeat = icmp slt i32 %inc, %n
  br i1 %repeat, label %slow, label %exit
exit:
  %result = phi i32 [%sum, %fast], [%inc, %slow]
  ret i32 %result
}

define i32 @undef_limit(i32 noundef range(i32 1, 9) %step, i32 %limit) "java-method" {
; CHECK-LABEL: @undef_limit(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  %bound = icmp sle i32 %limit, 2147483640
  br i1 %bound, label %loop, label %bail
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %next = add i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %next
bail:
  ret i32 -1
}

define i32 @undef_init(i32 noundef range(i32 1, 9) %step, i32 %initial) "java-method" {
; CHECK-LABEL: @undef_init(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
entry:
  %bound = icmp sle i32 %initial, 2147483639
  br i1 %bound, label %loop, label %bail
loop:
  %i = phi i32 [%initial, %entry], [%next, %loop]
  %next = add i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, 2147483640
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %next
bail:
  ret i32 -1
}

; Without versioning the limit can be INT_MAX. Even a step of two can
; wrap forever. Only the guarded copy may assume signed progress.
define i32 @dynamic_limit(i32 noundef %n, i32 noundef %s, i32 %x) "java-method" {
; CHECK-LABEL: @dynamic_limit(
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; GUARD-LABEL: @dynamic_limit(
; GUARD: %loop_limit.no_wrap = icmp sle i32 %n, 2147483644
; GUARD: %next.loop_limit.slow = add i32 %i.loop_limit.slow, %step
; GUARD: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow, i32 %sum.loop_limit.slow) ]
; GUARD: %next = add nsw i32 %i, %step
; GUARD-NOT: call hotspotcc void @jeandle.safepoint_poll
; GUARD: ret i32
entry:
  %low = and i32 %s, 3
  %step = add nuw nsw i32 %low, 1
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %acc = phi i32 [ %x, %entry ], [ %sum, %loop ]
  %product = mul i32 %acc, 31
  %sum = xor i32 %product, %i
  %next = add i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i32 %sum) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  %result = phi i32 [ %x, %entry ], [ %sum, %loop ]
  ret i32 %result
}

define void @nonnegative_step(i32 noundef %n, i32 noundef %s) "java-method" {
; GUARD-LABEL: @nonnegative_step(
; GUARD-NOT: loop_limit
; GUARD: %next = add i32 %i, %step
; GUARD: call hotspotcc void @jeandle.safepoint_poll
entry:
  %step = and i32 %s, 3
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; The step doubles as the start. Freezing a poison start for the guard
; could replace the in-loop increment by an arbitrary integer.
define void @unstable_step_and_start(i32 noundef %n, i32 noundef %s) "java-method" {
; GUARD-LABEL: @unstable_step_and_start(
; GUARD-NOT: loop_limit
; GUARD: %next = add i32 %i, %step
; GUARD: call hotspotcc void @jeandle.safepoint_poll
entry:
  %low = and i32 %s, 3
  %step = or disjoint i32 %low, 1
  br label %loop
loop:
  %i = phi i32 [ %step, %entry ], [ %next, %loop ]
  %next = add i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

!java-method-compilation = !{}
