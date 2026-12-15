; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S %s | FileCheck %s
; RUN: sed 's/add nuw i32 %iv, %end/add nsw i32 %iv, %end/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/add nuw i32 %iv, %end/add i32 %iv, %other/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/lshr i32/lshr exact i32/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/add i32 %iv, 1/add i32 %iv, 3/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=KEEP

; Use the unit controller to bound the midpoint. The actual address and
; every value observed by the failing copy must still use the midpoint.
declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr noundef) nounwind willreturn memory(read)
declare void @effect(i64)

define i32 @midpoint(ptr noundef nonnull %a, i32 noundef %end, i32 noundef %other) {
; CHECK-LABEL: define i32 @midpoint(
; CHECK: loop.affine.check:
; CHECK: loop.affine.slow:
; CHECK: %ok.affine.slow = icmp ult i32 %mid.affine.slow, %length
; CHECK: loop:
; CHECK: br i1 true
; CHECK: %wide = zext i32 %mid to i64
; KEEP-LABEL: define i32 @midpoint(
; KEEP-NOT: affine.check
; KEEP: br i1 %ok
entry:
  %length = call i32 @jeandle.arraylength(ptr %a)
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [ 0, %preheader ], [ %next, %body ]
  %sum = add nuw i32 %iv, %end
  %mid = lshr i32 %sum, 1
  %ok = icmp ult i32 %mid, %length
  br i1 %ok, label %body, label %fail
body:
  %wide = zext i32 %mid to i64
  call void @effect(i64 %wide)
  %next = add i32 %iv, 1
  %again = icmp ult i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  ret i32 %mid
exit:
  ret i32 0
}
!java-method-compilation = !{}
