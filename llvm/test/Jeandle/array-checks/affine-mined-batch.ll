; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S %s | FileCheck %s
;
; The inner loop of a nest that strip mining built by induction has no
; constant trip count: each entry runs one batch of at most the strip-mining
; interval. Without a profile that interval is its trip count, as the constant
; batch bound is for a budget-mined loop. The result of the check leaves the
; loop, so only its branch is saved: the guard of a wide controller costs
; twice what ten iterations save and is worth a batch.

declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr noundef) nounwind willreturn memory(read)
declare void @jeandle.safepoint_poll()

define i1 @mined_wide_controller(ptr noundef nonnull %values, i32 noundef range(i32 0, -2147483648) %limit) {
; CHECK-LABEL: define i1 @mined_wide_controller(
; CHECK: loop.affine.check:
; CHECK: %affine.safe = and i1 %affine.no_wrap, %affine.range
; CHECK-NEXT: br i1 %affine.safe, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: loop.affine.slow:
; CHECK: %scaled.index.affine.slow = mul nsw i32
; CHECK: %ok.affine.slow = icmp ult i32
; CHECK: loop:
; CHECK-NEXT: %i = phi i64 [ %base, %loop.affine.fast ], [ %next, %body ]
; CHECK: br i1 true, label %body, label %fail.loopexit
; CHECK: body:
; CHECK: %scaled = ashr exact i64 %sext, 30
; CHECK: outer.poll:
; CHECK-NEXT: call void @jeandle.safepoint_poll()
; CHECK-NEXT: %rest = sub i64 %limit.wide, %batch.end
; CHECK-NEXT: %chunk = call i64 @llvm.umin.i64(i64 %rest, i64 1000)
; CHECK-NEXT: %next.end = add i64 %batch.end, %chunk
; CHECK-NEXT: br label %loop.affine.check
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %outer.ph, label %exit

outer.ph:
  %limit.wide = zext nneg i32 %limit to i64
  %first.chunk = call i64 @llvm.umin.i64(i64 %limit.wide, i64 1000)
  br label %outer

outer:
  %batch.end = phi i64 [ %first.chunk, %outer.ph ], [ %next.end, %outer.poll ]
  %base = phi i64 [ 0, %outer.ph ], [ %batch.end, %outer.poll ]
  %length = call i32 @jeandle.arraylength(ptr %values)
  br label %loop

loop:
  %i = phi i64 [ %base, %outer ], [ %next, %body ]
  %index = trunc i64 %i to i32
  %scaled.index = mul nsw i32 %index, 3
  %ok = icmp ult i32 %scaled.index, %length
  br i1 %ok, label %body, label %fail

body:
  %sext = shl i64 %i, 32
  %scaled = ashr exact i64 %sext, 30
  %addr = getelementptr inbounds i8, ptr %values, i64 %scaled
  %value = load atomic i32, ptr %addr unordered, align 4
  %next = add i64 %i, 1
  %done = icmp eq i64 %next, %batch.end
  br i1 %done, label %outer.latch, label %loop

fail:
  ret i1 %ok

outer.latch:
  %more = icmp slt i64 %batch.end, %limit.wide
  br i1 %more, label %outer.poll, label %exit

outer.poll:
  call void @jeandle.safepoint_poll() "jeandle.strip-mined-poll"
  %rest = sub i64 %limit.wide, %batch.end
  %chunk = call i64 @llvm.umin.i64(i64 %rest, i64 1000)
  %next.end = add i64 %batch.end, %chunk
  br label %outer

exit:
  ret i1 false
}

; The same nest without the poll of a strip-mined backedge: an ordinary
; nested loop keeps the conservative trip count and its check.
define i1 @unmined_wide_controller(ptr noundef nonnull %values, i32 noundef range(i32 0, -2147483648) %limit) {
; CHECK-LABEL: define i1 @unmined_wide_controller(
; CHECK-NOT: affine
; CHECK: loop:
; CHECK: %index = trunc i64 %i to i32
; CHECK: %scaled.index = mul nsw i32 %index, 3
; CHECK: %ok = icmp ult i32 %scaled.index, %length
; CHECK: br i1 %ok, label %body, label %fail
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %outer.ph, label %exit

outer.ph:
  %limit.wide = zext nneg i32 %limit to i64
  %first.chunk = call i64 @llvm.umin.i64(i64 %limit.wide, i64 1000)
  br label %outer

outer:
  %batch.end = phi i64 [ %first.chunk, %outer.ph ], [ %next.end, %outer.poll ]
  %base = phi i64 [ 0, %outer.ph ], [ %batch.end, %outer.poll ]
  %length = call i32 @jeandle.arraylength(ptr %values)
  br label %loop

loop:
  %i = phi i64 [ %base, %outer ], [ %next, %body ]
  %index = trunc i64 %i to i32
  %scaled.index = mul nsw i32 %index, 3
  %ok = icmp ult i32 %scaled.index, %length
  br i1 %ok, label %body, label %fail

body:
  %sext = shl i64 %i, 32
  %scaled = ashr exact i64 %sext, 30
  %addr = getelementptr inbounds i8, ptr %values, i64 %scaled
  %value = load atomic i32, ptr %addr unordered, align 4
  %next = add i64 %i, 1
  %done = icmp eq i64 %next, %batch.end
  br i1 %done, label %outer.latch, label %loop

fail:
  ret i1 %ok

outer.latch:
  %more = icmp slt i64 %batch.end, %limit.wide
  br i1 %more, label %outer.poll, label %exit

outer.poll:
  call void @jeandle.safepoint_poll()
  %rest = sub i64 %limit.wide, %batch.end
  %chunk = call i64 @llvm.umin.i64(i64 %rest, i64 1000)
  %next.end = add i64 %batch.end, %chunk
  br label %outer

exit:
  ret i1 false
}

declare i64 @llvm.umin.i64(i64, i64)

!java-method-compilation = !{}
