; RUN: opt -passes=pre-pea-full-unroll -verify-each -S %s | FileCheck %s
;
; Keep four iterations for the common short case. The remaining loop
; should not reuse the original weights or inherit a permanent unroll ban.
define i32 @short_sample(ptr %a, i32 %n) !prof !0 {
; CHECK-LABEL: @short_sample(
; CHECK-COUNT-4: load atomic
; CHECK: loop:
; CHECK: load atomic
; CHECK: br i1 %more, label %loop, label %exit.loopexit, !llvm.loop ![[ID:[0-9]+]]
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %add, %loop ]
  %p = getelementptr i32, ptr %a, i32 %iv
  %v = load atomic i32, ptr %p unordered, align 4, !jeandle.array.access !2
  %add = add i32 %v, %sum
  %next = add i32 %iv, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !1
exit:
  ret i32 %add
}

; A source hint takes precedence even if it describes a peeled loop.
define void @keep_hint(ptr %a, i32 %n) !prof !0 {
; CHECK-LABEL: @keep_hint(
; CHECK-NOT: load atomic
; CHECK: loop:
; CHECK: load atomic
; CHECK: br i1 %more, label %loop, label %exit, !prof {{.*}}, !llvm.loop ![[KEEP:[0-9]+]]
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %p = getelementptr i32, ptr %a, i32 %iv
  %v = load atomic i32, ptr %p unordered, align 4, !jeandle.array.access !2
  %next = add i32 %iv, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !1, !llvm.loop !3
exit:
  ret void
}

; Ordinary arithmetic stays under the standard unroller's policy.
define i32 @scalar(i32 %n, i32 %x) !prof !0 {
; CHECK-LABEL: @scalar(
; CHECK: br i1 %more, label %loop, label %exit.loopexit, !prof {{.*}}, !llvm.loop ![[SCALAR:[0-9]+]]
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ %x, %entry ], [ %add, %loop ]
  %add = xor i32 %iv, %sum
  %next = add i32 %iv, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !1
exit:
  ret i32 %add
}

; CHECK: ![[ID]] = distinct !{![[ID]], ![[PEEL:[0-9]+]], ![[TRIPS:[0-9]+]]}
; CHECK: ![[PEEL]] = !{!"llvm.loop.peeled.count", i32 4}
; CHECK: ![[TRIPS]] = !{!"llvm.loop.estimated_trip_count", i32 0}
; CHECK: ![[KEEP]] = distinct !{![[KEEP]], ![[DISABLE:[0-9]+]], ![[PEEL]], ![[TRIPS]]}
; CHECK: ![[DISABLE]] = !{!"llvm.loop.unroll.disable"}
; CHECK: ![[SCALAR]] = distinct !{![[SCALAR]], ![[PEEL]], ![[TRIPS]], ![[DISABLE]]}

!java-method-compilation = !{}
!0 = !{!"function_entry_count", i64 2432}
!1 = !{!"branch_weights", i32 3, i32 1}
!2 = !{}
!3 = distinct !{!3, !4, !5, !6}
!4 = !{!"llvm.loop.unroll.disable"}
!5 = !{!"llvm.loop.peeled.count", i32 4}
!6 = !{!"llvm.loop.estimated_trip_count", i32 0}
