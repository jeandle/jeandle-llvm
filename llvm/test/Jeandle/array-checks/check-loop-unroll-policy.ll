; RUN: opt -passes=jeandle-check-loop-unroll-policy -verify-each -S %s | FileCheck %s
; RUN: opt -passes=jeandle-check-loop-unroll-policy -jeandle-check-loop-unroll-policy=false -S %s | FileCheck %s --check-prefix=OFF
;
; Runtime unrolling adds a dispatch and remainder to a short checked access
; after its checks have been hoisted. Keep constant/full and explicit policies.
; Pointer traversal has no runtime count to dispatch on; a bounded two-copy
; unroll can share invariant loads while preserving all early exits and polls.

declare void @jeandle.safepoint_poll()
declare void @unknown()

define i32 @short_counted(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @short_counted(
; CHECK: !llvm.loop ![[SHORT:[0-9]+]]
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !1
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @long_counted(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @long_counted(
; CHECK-NOT: !llvm.loop
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !5
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @checked_short(ptr %a, i32 %length, i32 %n) {
; CHECK-LABEL: define i32 @checked_short(
; CHECK: !llvm.loop ![[CHECKED:[0-9]+]]
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %latch, label %fail
fail:
  ret i32 -1
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !5
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @checked_long(ptr %a, i32 %length, i32 %n) {
; CHECK-LABEL: define i32 @checked_long(
; CHECK-NOT: !llvm.loop
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %latch, label %fail
fail:
  ret i32 -1
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !6
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @unprofiled(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @unprofiled(
; CHECK-NOT: !llvm.loop
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @constant(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @constant(
; CHECK-NOT: !llvm.loop
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 8
  br i1 %more, label %loop, label %exit, !prof !1
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @traversal(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @traversal(
; CHECK: !llvm.loop ![[WALK:[0-9]+]]
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %node = phi ptr [ %head, %entry ], [ %link, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  call void @jeandle.safepoint_poll()
  %link = load ptr, ptr %node
  %more = icmp ne ptr %link, null
  br i1 %more, label %loop, label %exit, !prof !2
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @short_traversal(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @short_traversal(
; CHECK-NOT: !llvm.loop
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %node = phi ptr [ %head, %entry ], [ %link, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  call void @jeandle.safepoint_poll()
  %link = load ptr, ptr %node
  %more = icmp ne ptr %link, null
  br i1 %more, label %loop, label %exit, !prof !1
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @calling_traversal(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @calling_traversal(
; CHECK-NOT: !llvm.loop
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %node = phi ptr [ %head, %entry ], [ %link, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  call void @unknown()
  call void @jeandle.safepoint_poll()
  %link = load ptr, ptr %node
  %more = icmp ne ptr %link, null
  br i1 %more, label %loop, label %exit, !prof !2
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @explicit(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @explicit(
; CHECK: !llvm.loop ![[EXPLICIT:[0-9]+]]
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %v = load i32, ptr %a, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !1, !llvm.loop !3
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

define i32 @unrelated(ptr %a, ptr %head, i32 %n) {
; CHECK-LABEL: define i32 @unrelated(
; CHECK-NOT: !llvm.loop
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %sum = phi i32 [ 0, %entry ], [ %added, %latch ]
  %v = load i32, ptr %a, align 4
  %added = add i32 %sum, %v
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !1
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %latch ]
  ret i32 %result
}

; CHECK: ![[SHORT]] = distinct !{![[SHORT]], ![[DISABLE:[0-9]+]]}
; CHECK: ![[DISABLE]] = !{!"llvm.loop.unroll.runtime.disable"}
; CHECK: ![[CHECKED]] = distinct !{![[CHECKED]], ![[DISABLE]]}
; CHECK: ![[WALK]] = distinct !{![[WALK]], ![[COUNT:[0-9]+]]}
; CHECK: ![[COUNT]] = !{!"llvm.loop.unroll.count", i32 2}
; CHECK: ![[EXPLICIT]] = distinct !{![[EXPLICIT]], ![[USER:[0-9]+]]}
; CHECK: ![[USER]] = !{!"llvm.loop.unroll.count", i32 8}
; OFF-NOT: llvm.loop.unroll.runtime.disable
; OFF-NOT: !{!"llvm.loop.unroll.count", i32 2}
!0 = !{i32 17}
!1 = !{!"branch_weights", i32 7, i32 1}
!2 = !{!"branch_weights", i32 63, i32 1}
!3 = distinct !{!3, !4}
!4 = !{!"llvm.loop.unroll.count", i32 8}
!java-method-compilation = !{}
!5 = !{!"branch_weights", i32 13, i32 1}
!6 = !{!"branch_weights", i32 16, i32 1}
