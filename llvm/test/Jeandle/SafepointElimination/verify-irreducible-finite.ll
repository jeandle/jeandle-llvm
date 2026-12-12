; RUN: opt -passes='verify<jeandle-safepoint-coverage>,verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed '/^  call hotspotcc void @jeandle.safepoint_poll/d' %s > %t
; RUN: not --crash opt -passes='verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %t 2>&1 | FileCheck %s
; CHECK: irreducible CFG with a poll-free cycle in function 'finite_with_polled_region'

declare hotspotcc void @jeandle.safepoint_poll()

define void @finite_with_polled_region(ptr %out, ptr %flag, i1 %direct) "java-method" {
entry:
  br label %short
short:
  %i = phi i32 [ 0, %entry ], [ %next, %short ]
  store volatile i32 %i, ptr %out
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, 4
  br i1 %more, label %short, label %dispatch
dispatch:
  br i1 %direct, label %left, label %right
left:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"() ]
  br label %right
right:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"() ]
  %retry = load volatile i1, ptr %flag
  br i1 %retry, label %left, label %exit
exit:
  ret void
}
