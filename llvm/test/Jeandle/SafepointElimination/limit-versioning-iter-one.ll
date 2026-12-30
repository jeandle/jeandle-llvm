; RUN: opt -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning' -jeandle-loop-strip-mining-iter=1 -verify-each -S %s | FileCheck %s --check-prefix=ONE
; RUN: opt -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning' -jeandle-loop-strip-mining-iter=2 -verify-each -S %s | FileCheck %s --check-prefix=TWO
; RUN: opt -passes='loop-simplify,lcssa,safepoint-loop-limit-versioning' -jeandle-loop-strip-mining-iter=0 -verify-each -S %s | FileCheck %s --check-prefix=ZERO

; Interval 1 is degenerate: the miner refuses a batch below 2 iterations, so
; versioning must not clone a slow path that is never strip-mined. A positive
; interval >= 2 and interval 0 keep versioning the wider-step strict loop.

define void @jeandle.safepoint_poll() {
  ret void
}

; ONE-LABEL: @exclusive_up(
; ONE-NOT: loop_limit
; TWO-LABEL: @exclusive_up(
; TWO: loop_limit.no_wrap
; ZERO-LABEL: @exclusive_up(
; ZERO: loop_limit.no_wrap
define i32 @exclusive_up(i32 noundef %start, i32 noundef %limit) "java-method" {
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
