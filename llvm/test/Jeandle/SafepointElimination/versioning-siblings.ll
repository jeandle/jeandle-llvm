; RUN: opt -passes='safepoint-strip-mining<inclusive-loop-versioning>' -jeandle-enable-inclusive-loop-versioning -verify-each -debug-pass-manager -S %s -o %t 2>&1 | FileCheck %s --check-prefix=ANALYSIS
; RUN: FileCheck %s --check-prefix=GUARD < %t
; RUN: opt -passes=safepoint-loop-limit-versioning -jeandle-loop-strip-mining-iter=0 -verify-each -debug-pass-manager -S %s -o %t 2>&1 | FileCheck %s --check-prefix=ANALYSIS
; RUN: FileCheck %s --check-prefix=LIMIT < %t
; LIMIT: first.loop_limit.no_wrap.check:
; LIMIT: second.loop_limit.no_wrap.check:
; ANALYSIS: Running analysis: ScalarEvolutionAnalysis on siblings
; ANALYSIS-NOT: Running analysis: {{(Loop|DominatorTree|ScalarEvolution)}}Analysis on siblings
; GUARD: first.inclusive.no_wrap.check:
; GUARD: second.inclusive.no_wrap.check:

declare hotspotcc void @jeandle.safepoint_poll()

define i32 @siblings(i32 %start, i32 %a, i32 %b, ptr %out) "java-method" {
entry:
  br label %first
first:
  %i = phi i32 [ %start, %entry ], [ %next, %first ]
  %next = add i32 %i, 1
  store i32 %next, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sle i32 %next, %a
  br i1 %more, label %first, label %between
between:
  %initial = phi i32 [ %next, %first ]
  br label %second
second:
  %j = phi i32 [ %initial, %between ], [ %inc, %second ]
  %inc = add i32 %j, 1
  store i32 %inc, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
  %done = icmp sgt i32 %inc, %b
  br i1 %done, label %exit, label %second
exit:
  %result = phi i32 [ %inc, %second ]
  ret i32 %result
}

!java-method-compilation = !{}

; A switch can carry several copies of an exit edge. Dominance sees one
; edge per source/destination pair, while the exit PHI needs all copies.
; GUARD: switch.header.inclusive.no_wrap.check:
; LIMIT: switch.header.loop_limit.no_wrap.check:
define i32 @duplicate_exits(i32 %start, i32 %limit, ptr %flag) "java-method" {
entry:
  br label %switch.header
switch.header:
  %i = phi i32 [ %start, %entry ], [ %next, %latch ]
  %value = load volatile i32, ptr %flag
  switch i32 %value, label %latch [ i32 0, label %exit
                                   i32 1, label %exit ]
latch:
  %next = add i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sle i32 %next, %limit
  br i1 %more, label %switch.header, label %exit
exit:
  %result = phi i32 [ %i, %switch.header ], [ %i, %switch.header ], [ %next, %latch ]
  ret i32 %result
}
