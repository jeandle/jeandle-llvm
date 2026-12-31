; RUN: opt -passes='loop-simplify,lcssa,safepoint-budget-strip-mining' -jeandle-loop-strip-mining-iter=4 -jeandle-safepoint-max-loop-clone-instructions=28 -verify-each -S %s | FileCheck %s --check-prefix=LIMIT
; RUN: opt -passes='loop-simplify,lcssa,safepoint-budget-strip-mining' -jeandle-loop-strip-mining-iter=4 -jeandle-safepoint-max-loop-clone-instructions=30 -verify-each -S %s | FileCheck %s --check-prefix=FIT
; RUN: opt -passes='loop-simplify,lcssa,safepoint-budget-strip-mining' -jeandle-loop-strip-mining-iter=4 -jeandle-safepoint-max-loop-clone-instructions=143 -verify-each -S %s | FileCheck %s --check-prefix=BAND
; RUN: opt -passes='loop-simplify,lcssa,safepoint-budget-strip-mining' -jeandle-loop-strip-mining-iter=4 -verify-each -S %s | FileCheck %s

declare hotspotcc void @jeandle.safepoint_poll()

; A shared exit has one input for each edge, including repeated switch
; destinations. All four inputs and their cloned counterparts must survive.
; LIMIT-LABEL: define i32 @edges(
; LIMIT-NOT: batch.outer
; LIMIT: ret i32
; Each exit input adds one cloned value to an existing PHI. The four
; inputs fit the remaining four units after accounting for the edges.
; FIT-LABEL: define i32 @edges(
; FIT: batch.outer:
; FIT: ret i32
; CHECK-LABEL: define i32 @edges(
; CHECK: batch.outer:
; CHECK: exit:
; CHECK-NEXT: %result = phi i32 [ %x, %head ], [ %x, %head ], [ %x, %head ], [ %y, %latch ], [ %x.fast, %head.fast ], [ %x.fast, %head.fast ], [ %x.fast, %head.fast ], [ %y.fast, %latch.fast ]
define i32 @edges(ptr %flag) "java-method" {
entry:
  br label %head
head:
  %x = load volatile i32, ptr %flag
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %x) ]
  switch i32 %x, label %latch [ i32 0, label %exit
                                 i32 1, label %exit
                                 i32 2, label %exit ]
latch:
  %y = load volatile i32, ptr %flag
  %again = icmp ne i32 %y, 0
  br i1 %again, label %head, label %exit
exit:
  %result = phi i32 [ %x, %head ], [ %x, %head ], [ %x, %head ], [ %y, %latch ]
  ret i32 %result
}

; A short loop body can carry a large deoptimization state.
; LIMIT-LABEL: define void @state(
; LIMIT-NOT: batch.outer
; LIMIT: ret void
; FIT-LABEL: define void @state(
; FIT-NOT: batch.outer
; FIT: ret void
; CHECK-LABEL: define void @state(
; CHECK: batch.outer:
; CHECK: ret void
define void @state(ptr %flag, i32 %v) "java-method" {
entry:
  br label %head
head:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v) ]
  %again = load volatile i1, ptr %flag
  br i1 %again, label %head, label %exit
exit:
  ret void
}

; The poll's deopt state is the largest term. This loop costs 144 units: 6 for
; the skeleton, 9 for the header, 126 for the poll and its 125 operands, and
; 3 for the loop-carried reference (its header PHI and its exit PHI input).
; BAND-LABEL: define ptr @carried(
; BAND-NOT: batch.outer
; BAND: call hotspotcc void @jeandle.safepoint_poll()
; BAND: ret ptr
; CHECK-LABEL: define ptr @carried(
; CHECK: batch.outer:
; CHECK: ret ptr
define ptr @carried(ptr %flag, ptr %object, i32 %v) "java-method" {
entry:
  br label %head
head:
  %current = phi ptr [ %object, %entry ], [ %next, %head ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v, i32 %v,
      i32 %v, i32 %v, i32 %v, i32 %v, i32 %v) ]
  %next = load volatile ptr, ptr %flag
  %again = icmp ne ptr %next, %object
  br i1 %again, label %head, label %exit
exit:
  %result = phi ptr [ %next, %head ]
  ret ptr %result
}

!java-method-compilation = !{}
