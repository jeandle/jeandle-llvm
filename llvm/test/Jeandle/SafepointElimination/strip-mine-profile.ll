; RUN: opt -passes='safepoint-strip-mining<strip-mining>' -verify-each -debug-pass-manager -S %s -o %t 2>&1 | FileCheck %s --check-prefix=ANALYSIS
; RUN: FileCheck %s --implicit-check-not='llvm.loop.estimated_trip_count' < %t
; RUN: opt -passes='safepoint-strip-mining<strip-mining>,verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -verify-each -disable-output %s

; RUN: sed -e 's/i32 4096/i8 255/' -e 's/i32 1, i32 1999/i64 1, i64 4294967296/' %s | opt -passes='safepoint-strip-mining<strip-mining>' -verify-each -S | FileCheck %s --check-prefix=WIDTH
; RUN: sed -e 's/i32 4096/i32 0/' -e 's/i32 1, i32 1999/i32 1, i32 -1/' %s | opt -passes='safepoint-strip-mining<strip-mining>' -verify-each -S | FileCheck %s --check-prefix=LIMIT

; Interpret narrow counts as unsigned. The branch weight reader accepts
; only 32-bit weights, even when the IR stores them in wider integers.
; WIDTH: br i1 %more, label %first, label %first.outer.latch, !prof ![[SMALL:[0-9]+]]
; WIDTH: br i1 %done, label %second.outer.latch, label %second{{$}}
; WIDTH: ![[SMALL]] = !{!"branch_weights", i32 254, i32 1}

; An explicit zero means the invocation count is unknown. The opposite
; extreme saturates at UINT_MAX trips, giving ceil(UINT_MAX / 1000) batches.
; LIMIT: br i1 %more, label %first, label %first.outer.latch, !llvm.loop
; LIMIT: br i1 %done, label %second.outer.latch, label %second, !prof ![[MAX:[0-9]+]]
; LIMIT: ![[MAX]] = !{!"branch_weights", i32 4294968, i32 -4294969}

declare hotspotcc void @jeandle.safepoint_poll()

; The dedicated exit of the first loop is the preheader of the next.
; Both poll moves can be proved against one snapshot of memory and the CFG.
; ANALYSIS: Running analysis: ScalarEvolutionAnalysis on siblings
; ANALYSIS: Running analysis: MemorySSAAnalysis on siblings
; ANALYSIS-NOT: Running analysis: {{(Loop|DominatorTree|ScalarEvolution|MemorySSA)}}Analysis on siblings
; CHECK-LABEL: define i32 @siblings(
; CHECK: br i1 %more, label %first, label %first.outer.latch, !prof ![[INNER:[0-9]+]], !llvm.loop ![[LOOP:[0-9]+]]
; CHECK: %start = phi i32 [ %outer.iv{{[0-9]*}}, %first.outer ]
; CHECK: br i1 %done, label %second.outer.latch, label %second, !prof ![[REV:[0-9]+]]
; CHECK-DAG: br i1 %outer.cond{{[0-9]*}}, label %first.outer.inner.entry, label %between, !prof ![[PRE:[0-9]+]]
; CHECK-DAG: br i1 %outer.cond{{[0-9]*}}, label %second.outer, label %exit, !prof ![[POST:[0-9]+]]
define i32 @siblings(i32 noundef %n, i32 noundef %limit, ptr %out) "java-method" {
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %preheader, label %skip
skip:
  ret i32 0
preheader:
  br label %first
first:
  %i = phi i32 [ 0, %preheader ], [ %next, %first ]
  %next = add nuw nsw i32 %i, 1
  store i32 %next, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %first, label %between, !prof !0, !llvm.loop !2
between:
  %start = phi i32 [ %next, %first ]
  br label %second
second:
  %j = phi i32 [ %start, %between ], [ %inc, %second ]
  %inc = add nsw i32 %j, 1
  store i32 %inc, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inc) ]
  %done = icmp sge i32 %inc, %limit
  br i1 %done, label %exit, label %second, !prof !1
exit:
  %result = phi i32 [ %inc, %second ]
  ret i32 %result
}

; The old conditional probabilities cannot give a trip count when iterations
; can also leave through a side exit. Preserve that side exit's own profile.
; CHECK-LABEL: define void @side_exit(
; CHECK: br i1 %stop, label %exit, label %latch, !prof ![[SIDE:[0-9]+]]
; CHECK: br i1 %more, label %header, label %header.outer.latch, !llvm.loop !{{[0-9]+}}{{$}}
; CHECK: br i1 %outer.cond, label %header.outer, label %exit{{$}}
define void @side_exit(i32 noundef %n, ptr %flag) "java-method" {
entry:
  br label %header
header:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %stop = load volatile i1, ptr %flag
  br i1 %stop, label %exit, label %latch, !prof !5
latch:
  %next = add nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %header, label %exit, !prof !0, !llvm.loop !2
exit:
  ret void
}

; 4096 iterations in five batches, then 2000 in two. The first outer
; branch tests before each batch, the second after each batch.
; CHECK-DAG: ![[INNER]] = !{!"branch_weights", i32 4091, i32 5}
; CHECK-DAG: ![[LOOP]] = distinct !{![[LOOP]], ![[DIRECTIVE:[0-9]+]]}
; CHECK-DAG: ![[DIRECTIVE]] = !{!"llvm.loop.unroll.disable"}
; CHECK-DAG: ![[REV]] = !{!"branch_weights", i32 2, i32 1998}
; CHECK-DAG: ![[PRE]] = !{!"branch_weights", i32 5, i32 1}
; CHECK-DAG: ![[POST]] = !{!"branch_weights", i32 1, i32 1}
; CHECK-DAG: ![[SIDE]] = !{!"branch_weights", i32 1, i32 100}

!java-method-compilation = !{}
!0 = !{!"branch_weights", i32 4095, i32 1}
!1 = !{!"branch_weights", i32 1, i32 1999}
!2 = distinct !{!2, !3, !4}
!3 = !{!"llvm.loop.estimated_trip_count", i32 4096}
!4 = !{!"llvm.loop.unroll.disable"}
!5 = !{!"branch_weights", i32 1, i32 100}
