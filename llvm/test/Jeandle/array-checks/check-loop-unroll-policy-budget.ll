; RUN: opt -passes=jeandle-check-loop-unroll-policy -debug-pass-manager -disable-output %s 2>&1 | FileCheck %s --implicit-check-not='Running analysis: ScalarEvolutionAnalysis'
;
; Ineligible loops must not construct ScalarEvolution just to reject a policy
; hint: absent array accesses, missing profiles and existing user policies are
; all decidable without recurrence analysis.

; CHECK: Running pass: CheckLoopUnrollPolicy on unrelated_array
define i32 @unrelated_array(ptr %array, i32 %n) {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %v = load i32, ptr %array
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %n
  br i1 %again, label %loop, label %exit, !prof !0
exit:
  ret i32 %v
}

; CHECK: Running pass: CheckLoopUnrollPolicy on unprofiled
define i32 @unprofiled(ptr %array, i32 %n) {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %v = load i32, ptr %array, !jeandle.array.access !1
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret i32 %v
}

; CHECK: Running pass: CheckLoopUnrollPolicy on explicit_policy
define i32 @explicit_policy(ptr %array, i32 %n) {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %v = load i32, ptr %array, !jeandle.array.access !1
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %n
  br i1 %again, label %loop, label %exit, !prof !0, !llvm.loop !2
exit:
  ret i32 %v
}

; CHECK: Running pass: CheckLoopUnrollPolicy on acyclic
define i32 @acyclic(ptr %array) {
entry:
  %v = load i32, ptr %array, !jeandle.array.access !1
  ret i32 %v
}

!0 = !{!"branch_weights", i32 7, i32 1}
!1 = !{i32 17}
!2 = distinct !{!2, !3}
!3 = !{!"llvm.loop.unroll.count", i32 2}
!java-method-compilation = !{}
