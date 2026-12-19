; RUN: opt -passes=jeandle-late-check-optimization -verify-each -S %s | FileCheck %s
; RUN: sed -e "/^  br i1 .*more/s/$/, !prof !1/" -e "/^  br i1 .*again/s/$/, !prof !2/" %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=SHORT
; RUN: sed -e "/^  br i1 .*more/s/$/, !prof !3/" -e "/^  br i1 .*again/s/$/, !prof !2/" %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=SMALL
; RUN: sed -e "/^  br i1 .*more/s/$/, !prof !4/" -e "/^  br i1 .*again/s/$/, !prof !2/" %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=ENOUGH
; RUN: sed -e "/^  br i1 .*more/s/$/, !prof !5/" -e "/^  br i1 .*again/s/$/, !prof !2, !llvm.loop !6/" %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=ROUND
; RUN: sed "/^  br i1 .*more/s/$/, !loop_constrainer.loop.clone !0/" %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=RESIDUAL
; RUN: sed 's/load atomic i32, ptr %field unordered/load atomic volatile i32, ptr %field unordered/' %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=VOLATILE
; RUN: sed 's/add nsw i32 %i, 1/add i32 %i, 3/' %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s --check-prefix=WRAP
;
; A post-tested loop always executes its first iteration, even if the field
; has decreased since the previous batch. Preserve natural-exit precedence
; when the two limits coincide, and pass the state of the last add to the poll.
declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(read)
declare void @jeandle.safepoint_poll()
declare i32 @llvm.experimental.deoptimize.i32(...)

define i32 @field_limit(ptr addrspace(1) noundef nonnull %a, ptr noundef align 4 dereferenceable(4) %field, i32 noundef %start) {
; RESIDUAL-LABEL: define i32 @field_limit(
; RESIDUAL-NOT: affine.check
; RESIDUAL: !loop_constrainer.loop.clone
; ENOUGH-LABEL: define i32 @field_limit(
; ENOUGH: @llvm.smax
; ENOUGH: batch.exit:
; ROUND-LABEL: define i32 @field_limit(
; ROUND: @llvm.smax
; ROUND: batch.exit:
; SMALL-LABEL: define i32 @field_limit(
; SMALL-NOT: batch.exit
; SMALL-NOT: @llvm.smax
; SMALL: br i1 %more, label %tick,
; SMALL: call void @jeandle.safepoint_poll()
; SHORT-LABEL: define i32 @field_limit(
; SHORT-NOT: affine.check
; SHORT-NOT: batch.exit
; SHORT-NOT: @llvm.smax
; SHORT: call void @jeandle.safepoint_poll()
; CHECK-LABEL: define i32 @field_limit(
; CHECK: load atomic i32, ptr %field unordered
; CHECK: @llvm.smax
; CHECK: @llvm.umin
; CHECK: br i1 %affine.range
; CHECK: loop.affine.fast:
; CHECK: loop:
; CHECK-NOT: br i1
; CHECK: %added = add i32
; CHECK-NOT: br i1
; CHECK: br i1 {{.*}}, label %loop, label %batch.exit
; CHECK: batch.exit:
; CHECK: icmp slt i32 {{.*}}, %batch.limit
; CHECK: br i1 {{.*}}, label %poll, label %done
; CHECK: call void @jeandle.safepoint_poll()
; VOLATILE-LABEL: @field_limit(
; VOLATILE-NOT: @llvm.umin
; VOLATILE: load atomic volatile i32, ptr %field unordered
; VOLATILE: call void @jeandle.safepoint_poll()
; WRAP-LABEL: @field_limit(
; WRAP-NOT: @llvm.umin
; WRAP: add i32 {{.*}}, 3
; WRAP: call void @jeandle.safepoint_poll()
entry:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  br label %batch
batch:
  %base = phi i32 [ %start, %entry ], [ %next, %poll ]
  %s = phi i32 [ 0, %entry ], [ %added, %poll ]
  br label %loop
loop:
  %i = phi i32 [ %base, %batch ], [ %next, %tick ]
  %t = phi i64 [ 0, %batch ], [ %inc, %tick ]
  %sum = phi i32 [ %s, %batch ], [ %added, %tick ]
  %ok = icmp ult i32 %i, %len, !jeandle.range.check !0
  br i1 %ok, label %body, label %fail, !jeandle.range.check !0
body:
  %p = getelementptr i32, ptr addrspace(1) %a, i32 %i
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  %next = add nsw i32 %i, 1
  %limit = load atomic i32, ptr %field unordered, align 4, !noundef !0
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %tick, label %done
tick:
  %inc = add nuw nsw i64 %t, 1
  %again = icmp ult i64 %inc, 1000
  br i1 %again, label %loop, label %poll
poll:
  call void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"(i32 %next, i32 %added) ]
  br label %batch
done:
  ret i32 %added
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %i, i32 %sum) ]
  ret i32 %r
}

!0 = !{}
!java-method-compilation = !{}
!1 = !{!"branch_weights", i32 1, i32 99}
!2 = !{!"branch_weights", i32 999, i32 1}
!3 = !{!"branch_weights", i32 7, i32 1}
!4 = !{!"branch_weights", i32 15, i32 1}
!5 = !{!"branch_weights", i32 29, i32 2}
!6 = !{!6, !7}
!7 = !{!"llvm.loop.jeandle.check.versioned"}
