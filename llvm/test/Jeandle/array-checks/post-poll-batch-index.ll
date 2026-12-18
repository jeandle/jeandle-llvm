; RUN: opt -passes='jeandle-late-check-optimization,verify<loops>,verify<domtree>,verify<memoryssa>' -verify-each -S %s | FileCheck %s
; RUN: sed 's/zext nneg/zext/' %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=MODULAR

declare void @jeandle.safepoint_poll()

; A checked main range may have a modular offset. Start the wide address
; recurrence with its original i32 sum, including any wrap in that sum.
define i32 @offset(ptr addrspace(1) %a, i32 noundef %start, i32 noundef %limit, i32 noundef %off) {
; CHECK-LABEL: @offset(
; CHECK: %[[INIT:[^ ]+]] = add i32 {{.*}}, %off
; CHECK: %[[BASE:.*]] = sext i32 %[[INIT]] to i64
; CHECK: loop:
; CHECK-NOT: add i32 {{.*}}, %off
; CHECK: %[[INDEX:.*]] = zext nneg i32 %batch.index to i64
; CHECK: %[[FIRST:.*]] = getelementptr i32, ptr addrspace(1) %a, i64 %[[BASE]]
; CHECK: getelementptr i32, ptr addrspace(1) %[[FIRST]], i64 %[[INDEX]]
; CHECK: load atomic
; CHECK: batch.exit:
; CHECK: call void @jeandle.safepoint_poll()
; MODULAR-LABEL: @offset(
; MODULAR: loop:
; MODULAR: %idx = add i32 %i, %off
; MODULAR: %wide = zext i32 %idx to i64
; MODULAR: load atomic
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
  %idx = add i32 %i, %off
  %wide = zext nneg i32 %idx to i64
  %addr = getelementptr inbounds i32, ptr addrspace(1) %a, i64 %wide
  %v = load atomic i32, ptr addrspace(1) %addr unordered, align 4, !jeandle.array.access !0
  %sum = add i32 %acc, %v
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
  ret i32 %sum
exit:
  ret i32 0
}

!0 = !{}
!1 = !{!"branch_weights", i32 1, i32 4095}
!2 = !{!"branch_weights", i32 1, i32 999}
!java-method-compilation = !{}
