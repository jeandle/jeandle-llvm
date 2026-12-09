; REQUIRES: native
; RUN: opt -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning,jeandle-long-counted-loop,safepoint-poll-elimination<early>,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -verify-each -S %s -o %t
; RUN: FileCheck %s < %t
; RUN: lli %t
; RUN: opt -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning,jeandle-long-counted-loop' -jeandle-loop-strip-mining-iter=1000 -verify-each -S %s | FileCheck %s --check-prefix=OFF --implicit-check-not=loop_limit.no_wrap --implicit-check-not=.outer.latch

@polls = global i32 0
define void @jeandle.safepoint_poll() {
  %old = load volatile i32, ptr @polls
  %new = add i32 %old, 1
  store volatile i32 %new, ptr @polls
  ret void
}

define i64 @inclusive_up(i64 noundef %start, i64 noundef %limit, i64 noundef %stop) "java-method" {
; CHECK-LABEL: @inclusive_up(
; CHECK: %loop_limit.no_wrap = icmp sle i64 %limit, 9223372036854775806
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i64 %next.loop_limit.slow) ]
; CHECK: head:
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: head.outer.latch:
; CHECK: call void @jeandle.safepoint_poll() {{.*}}"deopt"(i64 %outer.iv.next)
; OFF-LABEL: @inclusive_up(
entry:
  br label %head
head:
  %iv = phi i64 [ %start, %entry ], [ %next, %latch ]
  %next = add i64 %iv, 1
  %break = icmp eq i64 %iv, %stop
  br i1 %break, label %early, label %latch
latch:
  call void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %more = icmp sle i64 %next, %limit
  br i1 %more, label %head, label %done
early:
  %observed = phi i64 [ %iv, %head ]
  br label %exit
done:
  %last = phi i64 [ %next, %latch ]
  br label %exit
exit:
  %result = phi i64 [ %observed, %early ], [ %last, %done ]
  ret i64 %result
}

define i64 @exclusive_down(i64 noundef %start, i64 noundef %limit, i64 noundef %stop) "java-method" {
; CHECK-LABEL: @exclusive_down(
; CHECK: %loop_limit.no_wrap = icmp sge i64 %limit, -9223372036854775806
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i64 %next.loop_limit.slow) ]
; CHECK: head:
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: head.outer.latch:
; CHECK: call void @jeandle.safepoint_poll() {{.*}}"deopt"(i64 %outer.iv.next)
; OFF-LABEL: @exclusive_down(
entry:
  br label %head
head:
  %iv = phi i64 [ %start, %entry ], [ %next, %latch ]
  %next = add i64 %iv, -3
  %break = icmp eq i64 %iv, %stop
  br i1 %break, label %early, label %latch
latch:
  call void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %more = icmp sgt i64 %next, %limit
  br i1 %more, label %head, label %done
early:
  %observed = phi i64 [ %iv, %head ]
  br label %exit
done:
  %last = phi i64 [ %next, %latch ]
  br label %exit
exit:
  %result = phi i64 [ %observed, %early ], [ %last, %done ]
  ret i64 %result
}

define i64 @last_batchable_step(i64 noundef %start, i64 noundef %limit, i64 noundef %stop) "java-method" {
; CHECK-LABEL: @last_batchable_step(
; CHECK: %loop_limit.no_wrap = icmp sle i64 %limit, 9223372036138947926
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i64 %next.loop_limit.slow) ]
; CHECK: head:
; CHECK-NOT: call void @jeandle.safepoint_poll()
; CHECK: head.outer.latch:
; CHECK: call void @jeandle.safepoint_poll() {{.*}}"deopt"(i64 %outer.iv.next)
; OFF-LABEL: @last_batchable_step(
entry:
  br label %head
head:
  %iv = phi i64 [ %start, %entry ], [ %next, %latch ]
  %next = add i64 %iv, 715827882
  %break = icmp eq i64 %iv, %stop
  br i1 %break, label %early, label %latch
latch:
  call void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %more = icmp slt i64 %next, %limit
  br i1 %more, label %head, label %done
early:
  %observed = phi i64 [ %iv, %head ]
  br label %exit
done:
  %last = phi i64 [ %next, %latch ]
  br label %exit
exit:
  %result = phi i64 [ %observed, %early ], [ %last, %done ]
  ret i64 %result
}

define i64 @too_large_step(i64 noundef %start, i64 noundef %limit, i64 noundef %stop) "java-method" {
; CHECK-LABEL: @too_large_step(
; CHECK-NOT: loop_limit
; CHECK-NOT: .outer.latch
; CHECK: call void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
; CHECK-NOT: .outer.latch
; CHECK: ret i64
; OFF-LABEL: @too_large_step(
entry:
  br label %head
head:
  %iv = phi i64 [ %start, %entry ], [ %next, %latch ]
  %next = add i64 %iv, 715827883
  %break = icmp eq i64 %iv, %stop
  br i1 %break, label %early, label %latch
latch:
  call void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %more = icmp slt i64 %next, %limit
  br i1 %more, label %head, label %done
early:
  %observed = phi i64 [ %iv, %head ]
  br label %exit
done:
  %last = phi i64 [ %next, %latch ]
  br label %exit
exit:
  %result = phi i64 [ %observed, %early ], [ %last, %done ]
  ret i64 %result
}

; Safe limits leave a single outer poll for a short batch. The largest
; convertible stride admits exactly two iterations per batch.
define i32 @main() {
  %a = call i64 @inclusive_up(i64 9223372036854775800, i64 9223372036854775806, i64 0)
  %b = call i64 @exclusive_down(i64 -9223372036854775799, i64 -9223372036854775806, i64 0)
  %c = call i64 @last_batchable_step(i64 0, i64 2863311529, i64 -1)
  %n = load volatile i32, ptr @polls
  %a.ok = icmp eq i64 %a, 9223372036854775807
  %b.ok = icmp eq i64 %b, -9223372036854775808
  %c.ok = icmp eq i64 %c, 3579139410
  %n.ok = icmp eq i32 %n, 5

  ; The next update wraps on each slow path. A side exit observes the wrapped
  ; value before another update, or the ordinary exit observes the last update.
  %d = call i64 @inclusive_up(i64 9223372036854775806, i64 9223372036854775807, i64 -9223372036854775808)
  %e = call i64 @exclusive_down(i64 -9223372036854775806, i64 -9223372036854775807, i64 9223372036854775807)
  %f = call i64 @too_large_step(i64 0, i64 2147483650, i64 -1)
  %m = load volatile i32, ptr @polls
  %d.ok = icmp eq i64 %d, -9223372036854775808
  %e.ok = icmp eq i64 %e, 9223372036854775807
  %f.ok = icmp eq i64 %f, 2863311532
  %m.ok = icmp eq i32 %m, 12
  %ok.1 = and i1 %a.ok, %b.ok
  %ok.2 = and i1 %c.ok, %n.ok
  %ok.3 = and i1 %d.ok, %e.ok
  %ok.4 = and i1 %f.ok, %m.ok
  %ok.5 = and i1 %ok.1, %ok.2
  %ok.6 = and i1 %ok.3, %ok.4
  %ok = and i1 %ok.5, %ok.6
  %rc = select i1 %ok, i32 0, i32 1
  ret i32 %rc
}
