; RUN: opt -passes=jeandle-check-optimization -jeandle-affine-check-versioning=false -verify-each -S %s | FileCheck %s
declare i32 @llvm.experimental.deoptimize.i32(...)
!java-method-compilation = !{}

; The strict widened exit uses a nonnegative i32 update. For an i64 end
; above UINT32_MAX, every defined update still satisfies the original test.
define i32 @widened(ptr %a, i32 noundef range(i32 0, -2147483648) %len, i64 noundef %end) {
; CHECK-LABEL: @widened(
; CHECK: call i64 @llvm.umin.i64
; CHECK: call i32 @llvm.umin.i32
; CHECK: loop:
; CHECK-NOT: label %bad
; CHECK: load i32
; CHECK: call i32 (...) @llvm.experimental.deoptimize.i32
entry:
  %enter = icmp sgt i64 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %sum = phi i32 [ 0, %preheader ], [ %acc, %body ]
  %ok = icmp ult i32 %i, %len
  br i1 %ok, label %body, label %bad
body:
  %p = getelementptr i32, ptr %a, i32 %i
  %v = load i32, ptr %p
  %acc = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 1
  %wide = zext nneg i32 %next to i64
  %more = icmp ult i64 %wide, %end
  br i1 %more, label %loop, label %done, !prof !1
done:
  ret i32 %acc
bad:
  %ret = call i32 (...) @llvm.experimental.deoptimize.i32() [ "deopt"(i32 %i, i32 %sum) ]
  ret i32 %ret
exit:
  ret i32 0
}
!1 = !{!"branch_weights", i32 1023, i32 1}
