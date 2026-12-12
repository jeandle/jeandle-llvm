; REQUIRES: x86-registered-target
; RUN: opt -mtriple=x86_64-unknown-linux-gnu -verify-each -passes=safepoint-poll-elimination -S %s | FileCheck %s

declare hotspotcc void @jeandle.safepoint_poll()

define i32 @balanced(i1 %choose, i32 %x) "java-method" {
entry:
  br i1 %choose, label %left, label %right, !prof !0
left:
  %a = mul i32 %x, 31
  %b = xor i32 %a, 3
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %b) ]
  br label %join
right:
  %c = mul i32 %x, 17
  %d = xor i32 %c, 5
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %d) ]
  br label %join
join:
  %v = phi i32 [ %b, %left ], [ %d, %right ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v) ]
  ret i32 %v
}
; CHECK-LABEL: @balanced(
; CHECK: left:
; CHECK-NOT: @jeandle.safepoint_poll
; CHECK: right:
; CHECK-NOT: @jeandle.safepoint_poll
; CHECK: join:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v) ]

define i32 @biased(i1 %choose, i32 %x) "java-method" {
entry:
  br i1 %choose, label %left, label %right, !prof !1
left:
  %a = mul i32 %x, 31
  %b = xor i32 %a, 3
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %b) ]
  br label %join
right:
  %c = mul i32 %x, 17
  %d = xor i32 %c, 5
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %d) ]
  br label %join
join:
  %v = phi i32 [ %b, %left ], [ %d, %right ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v) ]
  ret i32 %v
}
; CHECK-LABEL: @biased(
; CHECK: left:
; CHECK: @jeandle.safepoint_poll
; CHECK: right:
; CHECK: @jeandle.safepoint_poll
; CHECK: join:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v) ]

define i32 @unprofiled(i1 %choose, i32 %x) "java-method" {
entry:
  br i1 %choose, label %left, label %right
left:
  %a = mul i32 %x, 31
  %b = xor i32 %a, 3
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %b) ]
  br label %join
right:
  %c = mul i32 %x, 17
  %d = xor i32 %c, 5
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %d) ]
  br label %join
join:
  %v = phi i32 [ %b, %left ], [ %d, %right ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v) ]
  ret i32 %v
}
; CHECK-LABEL: @unprofiled(
; CHECK: left:
; CHECK: @jeandle.safepoint_poll
; CHECK: right:
; CHECK: @jeandle.safepoint_poll
; CHECK: join:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v) ]

define i32 @expensive(i1 %choose, i32 %x) "java-method" {
entry:
  br i1 %choose, label %left, label %right, !prof !0
left:
  %mul = mul i32 %x, 53
  %mix = xor i32 %mul, 123
  %a = mul i32 %mix, 31
  %b = xor i32 %a, 3
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %b) ]
  br label %join
right:
  %c = mul i32 %x, 17
  %d = xor i32 %c, 5
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %d) ]
  br label %join
join:
  %v = phi i32 [ %b, %left ], [ %d, %right ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v) ]
  ret i32 %v
}
; CHECK-LABEL: @expensive(
; CHECK: left:
; CHECK: @jeandle.safepoint_poll
; CHECK: right:
; CHECK: @jeandle.safepoint_poll
; CHECK: join:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %v) ]

!0 = !{!"branch_weights", i32 51, i32 49}
!1 = !{!"branch_weights", i32 78, i32 22}
!java-method-compilation = !{}
