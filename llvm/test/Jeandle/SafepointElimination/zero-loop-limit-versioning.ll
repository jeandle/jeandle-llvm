; REQUIRES: native
; RUN: opt -jeandle-loop-strip-mining-iter=0 -verify-each -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning,safepoint-loop-limit-versioning,safepoint-poll-elimination<early>' -S %s -o %t
; RUN: FileCheck %s < %t
; RUN: lli %t
; RUN: opt -jeandle-loop-strip-mining-iter=0 -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning' -S %s -o %t.once
; RUN: opt -jeandle-loop-strip-mining-iter=0 -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning,safepoint-loop-limit-versioning' -S %s -o %t.twice
; RUN: diff %t.once %t.twice
; A positive interval has its own versioning mode for inclusive loops. The
; miner strips unit steps without a guard and refuses a runtime stride, so
; only a strict loop of a wider constant stride is versioned here. The
; POSITIVE run checks for each loop whether that guard exists.
; RUN: opt -jeandle-loop-strip-mining-iter=8 -verify-each -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning' -S %s | FileCheck %s --check-prefix=POSITIVE
; The induction miner then batches the fast clone of exclusive_down and
; moves its poll to the outer latch.
; RUN: opt -jeandle-loop-strip-mining-iter=8 -verify-each -passes='loop-simplify,lcssa,loop-rotate,safepoint-loop-limit-versioning,safepoint-poll-elimination<early>,safepoint-strip-mining<inclusive-loop-versioning>,safepoint-strip-mining<strip-mining>,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>' -S %s -o %t.mined
; RUN: FileCheck %s --check-prefix=MINED < %t.mined
; RUN: lli --entry-function=versioned_loops %t.mined

@visits = global i32 0
@polls = global i32 0

define void @jeandle.safepoint_poll() {
  %old = load volatile i32, ptr @polls
  %new = add i32 %old, 1
  store volatile i32 %new, ptr @polls
  ret void
}

; A side exit observes the carried value in both versions, including after a
; signed wrap. Its volatile observation supplies no trip-count proof.
define i32 @inclusive_up(i32 noundef %start, i32 noundef %limit, i32 %stop) "java-method" {
; CHECK-LABEL: @inclusive_up(
; CHECK: %loop_limit.first_iteration = icmp sle i32 %start, %limit
; CHECK: %loop_limit.no_wrap = icmp sle i32 %limit, 2147483646
; CHECK: %next.loop_limit.slow = add i32 %iv.loop_limit.slow, 1
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow) ]
; CHECK: %next = add nsw i32 %iv, 1
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: ret i32
; POSITIVE-LABEL: @inclusive_up(
; POSITIVE-NOT: loop_limit.no_wrap
; POSITIVE: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
entry:
  br label %head
head:
  %iv = phi i32 [ %start, %entry ], [ %next, %latch ]
  %next = add i32 %iv, 1
  %visits = load volatile i32, ptr @visits
  %visits.next = add i32 %visits, 1
  store volatile i32 %visits.next, ptr @visits
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %stop.now = icmp eq i32 %visits.next, %stop
  br i1 %stop.now, label %early, label %latch
latch:
  %more = icmp sle i32 %next, %limit
  br i1 %more, label %head, label %done
early:
  %early.result = phi i32 [ %iv, %head ]
  br label %exit
done:
  %last = phi i32 [ %next, %latch ]
  br label %exit
exit:
  %result = phi i32 [ %early.result, %early ], [ %last, %done ]
  ret i32 %result
}

define i32 @inclusive_down(i32 noundef %start, i32 noundef %limit) "java-method" {
; POSITIVE-LABEL: @inclusive_down(
; POSITIVE-NOT: loop_limit.no_wrap
; CHECK-LABEL: @inclusive_down(
; CHECK: %loop_limit.no_wrap = icmp sge i32 %limit, -2147483647
; CHECK: %next.loop_limit.slow = add i32 %iv.loop_limit.slow, -1
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow) ]
; CHECK: %next = add nsw i32 %iv, -1
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: ret i32
entry:
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %iv, -1
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sge i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  %last = phi i32 [ %next, %loop ]
  ret i32 %last
}

define i32 @exclusive_up(i32 noundef %start, i32 noundef %limit) "java-method" {
; POSITIVE-LABEL: @exclusive_up(
; POSITIVE: %loop_limit.no_wrap = icmp sle i32 %limit, 2147483645
; CHECK-LABEL: @exclusive_up(
; CHECK: %loop_limit.no_wrap = icmp sle i32 %limit, 2147483645
; CHECK: %next.loop_limit.slow = add i32 %iv.loop_limit.slow, 3
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow, i1 %more.loop_limit.slow) ]
; CHECK: %next = add nsw i32 %iv, 3
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: ret i32
entry:
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %iv, 3
  %more = icmp slt i32 %next, %limit
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i1 %more) ]
  br i1 %more, label %loop, label %exit
exit:
  %last = phi i32 [ %next, %loop ]
  ret i32 %last
}

; A runtime step in [1, 4] can overshoot the exclusive limit by three.
; The side exit makes the wrapped value observable without an unbounded run.
define i32 @dynamic_up(i32 noundef %start, i32 noundef %limit, i32 noundef %s) "java-method" {
; CHECK-LABEL: @dynamic_up(
; CHECK: %loop_limit.first_iteration = icmp slt i32 %start, %limit
; CHECK: %loop_limit.no_wrap = icmp sle i32 %limit, 2147483644
; CHECK: %next.loop_limit.slow = add i32 %iv.loop_limit.slow, %step
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow, i32 %step) ]
; CHECK: %next = add nsw i32 %iv, %step
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: ret i32
; POSITIVE-LABEL: @dynamic_up(
; POSITIVE-NOT: loop_limit.no_wrap
; POSITIVE: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i32 %step) ]
entry:
  %low = and i32 %s, 3
  %step = add nuw nsw i32 %low, 1
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %latch ]
  %next = add i32 %iv, %step
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i32 %step) ]
  %visits = load volatile i32, ptr @visits
  %visits.next = add i32 %visits, 1
  store volatile i32 %visits.next, ptr @visits
  %stop = icmp eq i32 %visits.next, 2
  br i1 %stop, label %early, label %latch
latch:
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
early:
  ret i32 %iv
exit:
  ret i32 %next
}

define i32 @exclusive_down(i32 noundef %start, i32 noundef %limit) "java-method" {
; POSITIVE-LABEL: @exclusive_down(
; POSITIVE: %loop_limit.no_wrap = icmp sge i32 %limit, -2147483646
; CHECK-LABEL: @exclusive_down(
; CHECK: %loop_limit.no_wrap = icmp sge i32 %limit, -2147483646
; CHECK: %next.loop_limit.slow = add i32 %iv.loop_limit.slow, -3
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow) ]
; CHECK: %next = add nsw i32 %iv, -3
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: ret i32
; MINED-LABEL: @exclusive_down(
; MINED-NOT: call void @jeandle.safepoint_poll()
; MINED: %loop_limit.first_iteration = icmp sgt i32 %start, %limit
; MINED-NEXT: br i1 %loop_limit.first_iteration, label %loop.loop_limit.no_wrap.check, label %loop.loop_limit.fast.ph.loop_limit.slow
; MINED: %loop_limit.no_wrap = icmp sge i32 %limit, -2147483646
; MINED: %next.loop_limit.slow = add i32 %iv.loop_limit.slow, -3
; MINED-NOT: call void @jeandle.safepoint_poll()
; MINED: %next = add nsw i32 %iv, -3
; MINED-NOT: call void @jeandle.safepoint_poll()
; MINED: loop.outer.latch:
; MINED-NEXT: %outer.iv.next = phi i32 [ %next, %loop ]
; MINED-NEXT: call void @jeandle.safepoint_poll() #[[POLL:[0-9]+]] [ "deopt"(i32 %outer.iv.next) ]
; MINED: call void @jeandle.safepoint_poll() #[[POLL]] [ "deopt"(i32 %next.loop_limit.slow.batch.state) ]
; MINED-NOT: call void @jeandle.safepoint_poll()
; MINED: define i32 @ne_up(
; MINED-DAG: attributes #[[POLL]] = { "jeandle.strip-mined-poll" }
entry:
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %iv, -3
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sgt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  %last = phi i32 [ %next, %loop ]
  ret i32 %last
}

define i32 @ne_up(i32 noundef %start, i32 noundef %limit) "java-method" {
; POSITIVE-LABEL: @ne_up(
; POSITIVE-NOT: loop_limit.no_wrap
; CHECK-LABEL: @ne_up(
; CHECK: %loop_limit.first_iteration = icmp slt i32 %start, %limit
; CHECK: %next.loop_limit.slow = add i32 %iv.loop_limit.slow, 1
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow) ]
; CHECK: %next = add nsw i32 %iv, 1
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: ret i32
entry:
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %iv, 1
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp eq i32 %next, %limit
  br i1 %done, label %exit, label %loop
exit:
  %last = phi i32 [ %next, %loop ]
  ret i32 %last
}

define i32 @ne_down(i32 noundef %start, i32 noundef %limit) "java-method" {
; POSITIVE-LABEL: @ne_down(
; POSITIVE-NOT: loop_limit.no_wrap
; CHECK-LABEL: @ne_down(
; CHECK: %loop_limit.first_iteration = icmp sgt i32 %start, %limit
; CHECK: %next.loop_limit.slow = add i32 %iv.loop_limit.slow, -1
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i32 %next.loop_limit.slow) ]
; CHECK: %next = add nsw i32 %iv, -1
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: ret i32
entry:
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %iv, -1
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp eq i32 %next, %limit
  br i1 %done, label %exit, label %loop
exit:
  %last = phi i32 [ %next, %loop ]
  ret i32 %last
}

; Exercise the last safe limit and the first unsafe limit for each strict
; stride. The side exits also check wrapping and an unordered first iteration.
define i32 @main() {
  store volatile i32 0, ptr @visits
  %a = call i32 @inclusive_up(i32 2147483645, i32 2147483646, i32 0)
  %b = call i32 @inclusive_down(i32 -2147483646, i32 -2147483647)
  %c = call i32 @exclusive_up(i32 2147483644, i32 2147483645)
  %d = call i32 @exclusive_down(i32 -2147483645, i32 -2147483646)
  %up = call i32 @ne_up(i32 -2, i32 2)
  %down = call i32 @ne_down(i32 2, i32 -2)
  store volatile i32 0, ptr @visits
  %safe.dynamic = call i32 @dynamic_up(i32 2147483643, i32 2147483644, i32 3)
  %safe.dynamic.ok = icmp eq i32 %safe.dynamic, 2147483647
  %safe.polls = load volatile i32, ptr @polls
  %a.ok = icmp eq i32 %a, 2147483647
  %b.ok = icmp eq i32 %b, -2147483648
  %c.ok = icmp eq i32 %c, 2147483647
  %d.ok = icmp eq i32 %d, -2147483648
  %safe.ok = icmp eq i32 %safe.polls, 0
  store volatile i32 0, ptr @visits
  %e = call i32 @inclusive_up(i32 2147483647, i32 2147483647, i32 2)
  %e.ok = icmp eq i32 %e, -2147483648
  store volatile i32 0, ptr @visits
  %f = call i32 @inclusive_up(i32 2147483647, i32 7, i32 2)
  %f.ok = icmp eq i32 %f, -2147483648
  %g = call i32 @exclusive_up(i32 2147483644, i32 2147483646)
  %g.ok = icmp eq i32 %g, 2147483647
  %h = call i32 @exclusive_down(i32 -2147483645, i32 -2147483647)
  %h.ok = icmp eq i32 %h, -2147483648
  %wrap.up = call i32 @ne_up(i32 2147483646, i32 -2147483648)
  %wrap.down = call i32 @ne_down(i32 -2147483647, i32 2147483647)
  store volatile i32 0, ptr @visits
  %wrap.dynamic = call i32 @dynamic_up(i32 2147483644, i32 2147483645, i32 3)
  %wrap.dynamic.ok = icmp eq i32 %wrap.dynamic, -2147483648
  %slow.polls = load volatile i32, ptr @polls
  %slow.ok = icmp eq i32 %slow.polls, 12
  %ab = and i1 %a.ok, %b.ok
  %cd = and i1 %c.ok, %d.ok
  %ef = and i1 %e.ok, %f.ok
  %abcd = and i1 %ab, %cd
  %gh = and i1 %g.ok, %h.ok
  %efgh = and i1 %ef, %gh
  %vals = and i1 %abcd, %efgh
  %counts = and i1 %safe.ok, %slow.ok
  %dynamic = and i1 %safe.dynamic.ok, %wrap.dynamic.ok
  %results = and i1 %vals, %dynamic
  %all = and i1 %results, %counts
  %rc = select i1 %all, i32 0, i32 1
  ret i32 %rc
}

; The miners get the versioned loops: a range of more than one batch with a
; partial last batch, the last safe limit, the first unsafe limit and an
; empty range. In exclusive_down the induction miner batches the fast clone;
; an empty range fails the first-iteration guard and leaves through the slow
; clone. exclusive_up keeps its latch compare in the deopt state, so the
; budget miner wraps both of its clones. A positive interval keeps polling,
; so the poll counts of main do not hold here.
define i32 @versioned_loops() {
  %up = call i32 @exclusive_up(i32 0, i32 3002)
  store volatile i32 0, ptr @polls
  %down = call i32 @exclusive_down(i32 3002, i32 0)
  ; The fast clone polls once per completed batch.
  %batch.polls = load volatile i32, ptr @polls
  %safe.up = call i32 @exclusive_up(i32 2147483644, i32 2147483645)
  %safe.down = call i32 @exclusive_down(i32 -2147483645, i32 -2147483646)
  %empty = call i32 @exclusive_down(i32 5, i32 5)
  %wrap.up = call i32 @exclusive_up(i32 2147483644, i32 2147483646)
  %wrap.down = call i32 @exclusive_down(i32 -2147483645, i32 -2147483647)
  %up.ok = icmp eq i32 %up, 3003
  %down.ok = icmp eq i32 %down, -1
  %batched = icmp ugt i32 %batch.polls, 1
  %safe.up.ok = icmp eq i32 %safe.up, 2147483647
  %safe.down.ok = icmp eq i32 %safe.down, -2147483648
  %empty.ok = icmp eq i32 %empty, 2
  %wrap.up.ok = icmp eq i32 %wrap.up, 2147483647
  %wrap.down.ok = icmp eq i32 %wrap.down, -2147483648
  %ok = and i1 %up.ok, %down.ok
  %ok.1 = and i1 %ok, %batched
  %ok.2 = and i1 %ok.1, %safe.up.ok
  %ok.3 = and i1 %ok.2, %safe.down.ok
  %ok.4 = and i1 %ok.3, %empty.ok
  %ok.5 = and i1 %ok.4, %wrap.up.ok
  %ok.6 = and i1 %ok.5, %wrap.down.ok
  %rc = select i1 %ok.6, i32 0, i32 1
  ret i32 %rc
}

; The literal limit always fails the guard, and the original can wrap
; indefinitely. Leave just the original polling loop.
define void @always_wrap(i32 %start) "java-method" {
; POSITIVE-LABEL: @always_wrap(
; POSITIVE-NOT: loop_limit.no_wrap
; CHECK-LABEL: @always_wrap(
; CHECK-NOT: loop_limit
; CHECK: call void @jeandle.safepoint_poll()
; CHECK-NOT: loop_limit
; CHECK: ret void
entry:
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %iv, 2
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sle i32 %next, 2147483647
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; Unit-stride strict comparisons do not need a version to prove finiteness.
define void @plain_strict(i32 noundef %limit) "java-method" {
; POSITIVE-LABEL: @plain_strict(
; POSITIVE-NOT: loop_limit.no_wrap
; CHECK-LABEL: @plain_strict(
; CHECK-NOT: loop_limit
; CHECK: ret void
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %iv, 1
  store volatile i32 %iv, ptr @visits
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @pinned_event() noduplicate {
  ret void
}

define void @nonduplicable(i32 noundef %start, i32 noundef %limit) "java-method" {
; POSITIVE-LABEL: @nonduplicable(
; POSITIVE-NOT: loop_limit.no_wrap
; CHECK-LABEL: @nonduplicable(
; CHECK-NOT: loop_limit
; CHECK: call void @pinned_event()
; CHECK: call void @jeandle.safepoint_poll()
; CHECK-NOT: loop_limit
; CHECK: ret void
entry:
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %iv, 1
  call void @pinned_event()
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sle i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}
