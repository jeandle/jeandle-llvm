; A long-loop budget only belongs to the bounded inner loop and its descendants.
; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=warn -disable-output %s 2>&1 | FileCheck %s --check-prefix=SIBLING
; SIBLING: loop with header 'unrelated' in function 'borrowed_budget' has an uncovered backedge

declare hotspotcc void @jeandle.safepoint_poll()

define void @borrowed_budget(ptr %sink) "java-method" {
entry:
  br label %main
main:
  %i = phi i64 [ 0, %entry ], [ %inext, %main ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %i) ]
  %inext = add nuw nsw i64 %i, 1
  %c = icmp ne i64 %inext, 99
  br i1 %c, label %main, label %bridge, !llvm.loop !0
bridge:
  br label %unrelated
unrelated:
  %j = phi i64 [ 0, %bridge ], [ %jnext, %unrelated ]
  store volatile i64 %j, ptr %sink
  %jnext = add nuw nsw i64 %j, 1
  %d = icmp ne i64 %jnext, 1234567890
  br i1 %d, label %unrelated, label %exit
exit:
  ret void
}
!0 = distinct !{!0, !1}
!1 = !{!"jeandle.long.counted.inner", i32 2147483645}

!java-method-compilation = !{}

; SIBLING-NOT: in function 'bounded'
; SIBLING: in function 'forged_long' has an uncovered backedge
; A valid origin still requires a fresh, finite trip bound.
define void @bounded() "java-method" {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%next, %loop]
  %next = add i64 %i, 1
  %done = icmp eq i64 %next, 4294967295
  br i1 %done, label %exit, label %loop, !llvm.loop !2
exit:
  ret void
}

define void @forged_long() "java-method" {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%next, %loop]
  %next = add i64 %i, 1
  %done = icmp eq i64 %next, 4294967296
  br i1 %done, label %exit, label %loop, !llvm.loop !2
exit:
  ret void
}

!2 = distinct !{!2, !3}
!3 = !{!"jeandle.bounded.long", i32 1}
