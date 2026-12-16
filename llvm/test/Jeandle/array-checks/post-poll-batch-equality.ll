; RUN: opt -passes='jeandle-late-check-optimization,verify<loops>,verify<domtree>,verify<memoryssa>' -verify-each -S %s | FileCheck %s
; RUN: sed 's/i32 noundef %%start/i32 %%start/' %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=FREEZE
; RUN: sed 's/%done = icmp eq i32 %next, %limit/%done = icmp eq i64 %%t, %end/; /^  %enter =/i\  %end = zext i32 %limit to i64' %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=CURRENT
; RUN: sed 's/add i32 %i, 1/add i32 %i, 3/' %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=UNREACHABLE
; RUN: sed 's/icmp ult i32/icmp ne i32/' %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=UNORDERED

declare void @jeandle.safepoint_poll()
declare void @effect(i32)
@values = global [16 x i32] zeroinitializer, align 4

; A constrained main range can end at the same iteration as a full batch.
; Preserve its live-outs and the poll's distinct next-iteration state.
define i32 @main_range(i32 noundef %start, i32 noundef %limit) {
; CHECK-LABEL: @main_range(
; CHECK: @llvm.umin
; CHECK: loop:
; CHECK: call void @effect
; CHECK-NOT: br i1
; CHECK: br i1 {{.*}}, label %{{(batch.exit|loop)}}, label %{{(batch.exit|loop)}}
; CHECK: batch.exit:
; CHECK: icmp {{(ne|eq)}} i32
; CHECK: call void @jeandle.safepoint_poll() {{.*}} [ "deopt"(i32 {{.*}}, i32 {{.*}}) ]
; FREEZE-LABEL: @main_range(
; FREEZE: %[[START:.*]] = freeze i32 %start
; FREEZE: icmp ult i32 %[[START]], %limit
; FREEZE: %base = phi i32 {{.*}}%[[START]]
; FREEZE: batch.exit:
; CURRENT-LABEL: @main_range(
; CURRENT: @llvm.umin
; CURRENT: batch.exit:
; CURRENT: call void @jeandle.safepoint_poll()
; UNREACHABLE-LABEL: @main_range(
; UNREACHABLE-NOT: batch.exit
; UNREACHABLE: %next = add i32 %i, 3
; UNREACHABLE: call void @jeandle.safepoint_poll()
; UNORDERED-LABEL: @main_range(
; UNORDERED-NOT: batch.exit
; UNORDERED: call void @jeandle.safepoint_poll()
entry:
  %enter = icmp ult i32 %start, %limit
  br i1 %enter, label %batch, label %exit
batch:
  %base = phi i32 [ %start, %entry ], [ %next, %poll ]
  %s = phi i32 [ 0, %entry ], [ %sum, %poll ]
  br label %loop
loop:
  %i = phi i32 [ %base, %batch ], [ %next, %tick ]
  %acc = phi i32 [ %s, %batch ], [ %sum, %tick ]
  %t = phi i64 [ 0, %batch ], [ %inc, %tick ]
  %index = and i32 %i, 15
  %address = getelementptr i32, ptr @values, i32 %index
  %value = load atomic i32, ptr %address unordered, align 4, !jeandle.array.access !0
  call void @effect(i32 %value)
  %sum = add i32 %acc, %i
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %limit
  br i1 %done, label %selector, label %tick, !prof !1
tick:
  %inc = add nuw nsw i64 %t, 1
  %boundary = icmp ugt i64 %t, 998
  br i1 %boundary, label %poll, label %loop, !prof !2
poll:
  call void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"(i32 %next, i32 %sum) ]
  br label %batch
selector:
  %result = xor i32 %sum, %next
  ret i32 %result
exit:
  ret i32 0
}

!0 = !{}
!1 = !{!"branch_weights", i32 1, i32 4095}
!2 = !{!"branch_weights", i32 1, i32 999}
!java-method-compilation = !{}
