; RUN: opt -passes='loop-simplify,lcssa,safepoint-poll-elimination<loop-deletion-prep>' -jeandle-safepoint-max-work=18 -verify-each -S %s | FileCheck %s --check-prefix=LIMIT
; RUN: opt -passes='loop-simplify,lcssa,safepoint-poll-elimination<loop-deletion-prep>' -verify-each -S %s | FileCheck %s --check-prefix=FULL
;
; The allowance covers one proof per empty loop. Coalescing the exit polls
; must use the same allowance, even when deletion changes the CFG.
; LIMIT-LABEL: @two_loops(
; LIMIT-NOT: phi
; LIMIT: call void @jeandle.safepoint_poll() [ "deopt"(i32 1) ]
; LIMIT-NEXT: call void @jeandle.safepoint_poll() [ "deopt"(i32 2) ]
; FULL-LABEL: @two_loops(
; FULL-NOT: phi
; FULL-NOT: call void @jeandle.safepoint_poll() [ "deopt"(i32 1) ]
; FULL: call void @jeandle.safepoint_poll() [ "deopt"(i32 2) ]

declare void @jeandle.safepoint_poll()
!java-method-compilation = !{}

define void @two_loops() "java-method" {
entry:
  br label %first
first:
  %i = phi i32 [0, %entry], [%in, %first]
  call void @jeandle.safepoint_poll() ["deopt"(i32 %i)]
  %in = add nuw nsw i32 %i, 1
  %ic = icmp ult i32 %in, 4
  br i1 %ic, label %first, label %pre
pre:
  br label %second
second:
  %j = phi i32 [0, %pre], [%jn, %second]
  call void @jeandle.safepoint_poll() ["deopt"(i32 %j)]
  %jn = add nuw nsw i32 %j, 1
  %jc = icmp ult i32 %jn, 4
  br i1 %jc, label %second, label %exit
exit:
  call void @jeandle.safepoint_poll() ["deopt"(i32 1)]
  call void @jeandle.safepoint_poll() ["deopt"(i32 2)]
  ret void
}
