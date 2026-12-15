; RUN: opt -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -jeandle-loop-strip-mining-iter=0 -S < %s | FileCheck %s
; RUN: sed 's/%j.next, %m/%j.next, 99/' %s | opt -passes=safepoint-poll-elimination -jeandle-loop-strip-mining-iter=0 -S | FileCheck %s --check-prefix=SHORT
; RUN: sed 's/%j.next, %m/%j.next, 100/' %s | opt -passes=safepoint-poll-elimination -jeandle-loop-strip-mining-iter=0 -S | FileCheck %s --check-prefix=SHORT

; With periodic strip mining off, a small fixed product permits removal
; of both polls. A dynamic product keeps coverage in the parent.

declare hotspotcc void @jeandle.safepoint_poll()

define void @nested_outer(i32 %m) "java-method" gc "safepoint-in-loop-example" {
entry:
  br label %outer.header

outer.header:
  %i = phi i32 [ 0, %entry ], [ %i.next, %outer.latch ]
  br label %inner.header

inner.header:
  %j = phi i32 [ 0, %outer.header ], [ %j.next, %inner.header ]
  call hotspotcc void @jeandle.safepoint_poll()
  %j.next = add nsw i32 %j, 1
  %inner.cond = icmp slt i32 %j.next, %m
  br i1 %inner.cond, label %inner.header, label %outer.latch

outer.latch:
  call hotspotcc void @jeandle.safepoint_poll()
  %i.next = add nuw nsw i32 %i, 1
  %outer.cond = icmp slt i32 %i.next, 10
  br i1 %outer.cond, label %outer.header, label %exit

exit:
  ret void
}

!java-method-compilation = !{}

; CHECK-LABEL: @nested_outer(
; CHECK:       inner.header:
; CHECK-NOT:   call hotspotcc void @jeandle.safepoint_poll
; CHECK:       outer.latch:
; CHECK:       call hotspotcc void @jeandle.safepoint_poll
; CHECK:       ret void
; SHORT-LABEL: @nested_outer(
; SHORT-NOT:   call hotspotcc void @jeandle.safepoint_poll
; SHORT:       ret void

; If the uncounted grandparent can repeat, the descendant poll is its only
; coverage even though both intervening counted loops are themselves exempt.
define void @grandparent_needs_inner_poll(i1 %again) "java-method" {
entry:
  br label %outer
outer:
  br label %middle
middle:
  %i = phi i32 [ 0, %outer ], [ %i.next, %middle.latch ]
  br label %inner
inner:
  %j = phi i32 [ 0, %middle ], [ %j.next, %inner ]
  call hotspotcc void @jeandle.safepoint_poll()
  %j.next = add i32 %j, 1
  %inner.again = icmp slt i32 %j.next, 10
  br i1 %inner.again, label %inner, label %middle.latch
middle.latch:
  %i.next = add i32 %i, 1
  %middle.again = icmp slt i32 %i.next, 10
  br i1 %middle.again, label %middle, label %outer.latch
outer.latch:
  br i1 %again, label %outer, label %exit
exit:
  ret void
}
; CHECK-LABEL: @grandparent_needs_inner_poll(
; CHECK: inner:
; CHECK-NEXT: %j = phi
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: ret void
