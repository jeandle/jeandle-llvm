; RUN: opt -passes='safepoint-budget-strip-mining' -jeandle-loop-strip-mining-iter=4 -verify-each -debug-pass-manager -S %s -o %t 2>&1 | FileCheck %s --check-prefix=ANALYSIS
; RUN: FileCheck %s --implicit-check-not='llvm.loop.estimated_trip_count' < %t
; RUN: opt -passes='safepoint-budget-strip-mining,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=4 -jeandle-verify-safepoint-coverage=fatal -verify-each -disable-output %s

declare hotspotcc void @jeandle.safepoint_poll()

; Sequential loops with a moving poll, a cloned polling iteration, and
; another moving poll. The middle loop must keep its load after the poll.
; ANALYSIS: Running analysis: MemorySSAAnalysis on siblings
; ANALYSIS-NOT: Running analysis: {{(ScalarEvolution|MemorySSA)}}Analysis on siblings
; CHECK-LABEL: @siblings(
; CHECK: first.batch:
; CHECK: br i1 %a, label %first.batch.check, label %between, !prof ![[NATURAL:[0-9]+]]
; CHECK: second.fast:
; CHECK: second:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: %b = load volatile i1, ptr %flag
; CHECK: third.batch:
; CHECK-DAG: br i1 %batch.more{{[0-9]*}}, label %first, label %first.batch.poll, !prof ![[WRAP:[0-9]+]]
; CHECK-DAG: br i1 %batch.more{{[0-9]*}}, label %second.fast, label %second, !prof ![[CLONE:[0-9]+]]
; CHECK-DAG: br i1 %batch.more{{[0-9]*}}, label %third, label %third.batch.poll, !prof ![[WRAP]]
define void @siblings(ptr %flag) "java-method" {
entry:
  br label %first
first:
  %a = load volatile i1, ptr %flag
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"()]
  br i1 %a, label %first, label %between, !prof !0, !llvm.loop !1
between:
  br label %second
second:
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"()]
  %b = load volatile i1, ptr %flag
  br i1 %b, label %second, label %after, !llvm.loop !1
after:
  br label %third
third:
  %c = load volatile i1, ptr %flag
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"()]
  br i1 %c, label %third, label %exit
exit:
  ret void
}

; The poll of either child can cover the outer latch. Removing both
; would allow an unbounded sequence of one-iteration batches with no poll.
; CHECK-LABEL: @nested(
; CHECK: first.batch:
; CHECK: second:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: br i1 %b, label %second, label %latch
define void @nested(ptr %flag) "java-method" {
entry:
  br label %outer
outer:
  br label %first
first:
  %a = load volatile i1, ptr %flag
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"()]
  br i1 %a, label %first, label %between
between:
  br label %second
second:
  %b = load volatile i1, ptr %flag
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"()]
  br i1 %b, label %second, label %latch
latch:
  %c = load volatile i1, ptr %flag
  br i1 %c, label %outer, label %exit
exit:
  ret void
}

; CHECK-DAG: ![[NATURAL]] = !{!"branch_weights", i32 400, i32 1}
; CHECK-DAG: ![[WRAP]] = !{!"branch_weights", i32 3, i32 1}
; CHECK-DAG: ![[CLONE]] = !{!"branch_weights", i32 2, i32 1}

!java-method-compilation = !{}
!0 = !{!"branch_weights", i32 400, i32 1}
!1 = distinct !{!1, !2}
!2 = !{!"llvm.loop.estimated_trip_count", i32 401}
