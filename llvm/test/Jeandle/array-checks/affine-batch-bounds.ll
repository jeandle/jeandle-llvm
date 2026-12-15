; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning,verify<loops>,verify<domtree>' -verify-each -S %s | FileCheck %s
; RUN: sed 's/icmp slt i32 %end, %width/icmp sle i32 %end, %width/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=RETAIN
; RUN: sed 's/i32 noundef %width/i32 %width/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=RETAIN
; RUN: sed 's/i32 %remaining, i32 256/i32 %remaining, i32 undef/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=RETAIN
; RUN: sed 's/%new.end = call i32/%new.end = call range(i32 1, 16) i32/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=RETAIN
; RUN: sed 's/%inc = add nsw/%inc = add nuw nsw/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=RETAIN
; RUN: sed 's/icmp ult i32 %i, %bound/icmp slt i32 %i, %bound/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=RETAIN
; RUN: sed -e 's/i32 noundef %width)/i32 noundef %width, i1 noundef %flag)/' -e 's/icmp slt i32 %end, %width/icmp slt i1 %flag, false/' \
; RUN:     -e 's/^  %inc = add nsw i32 %end, 1/  %bit = add nsw i1 %flag, true\n  %inc = zext i1 %bit to i32/' %s \
; RUN:   | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=RETAIN
;
; A row can change at a batch boundary. Use this batch's length and
; preserve the original per-element checks on the fallback path.
declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr noundef) nounwind willreturn memory(read)
declare noundef ptr @reload()
declare void @consume(ptr, i32)

define i32 @rows(ptr noundef %first, i32 noundef %width) {
; CHECK-LABEL: define i32 @rows(
; CHECK: %start = phi i32
; CHECK: %len = call i32 @jeandle.arraylength(ptr %row)
; CHECK: icmp ult i32 %start, %end
; CHECK: icmp ule i32 %end, %len
; CHECK: br i1 {{.*}}, label %inner.affine.fast, label %{{.*}}affine.slow
; CHECK: inner.affine.slow:
; CHECK: %ok.affine.slow = icmp ult i32 %i.affine.slow, %bound
; CHECK: br i1 %ok.affine.slow,
; CHECK: inner:
; CHECK: br i1 true, label %body,
; CHECK: call void @consume(ptr %row, i32 %i)
; CHECK: %done = icmp eq i32 %next, %end
; CHECK: %new.row = call ptr @reload()
; RETAIN-LABEL: define i32 @rows(
; RETAIN-NOT: affine.fast
; RETAIN: br i1 %ok, label %body, label %fail
entry:
  %count = call i32 @llvm.umin.i32(i32 %width, i32 256)
  %initial = call i32 @llvm.smax.i32(i32 %count, i32 1)
  br label %batch

batch:
  %end = phi i32 [ %initial, %entry ], [ %new.end, %advance ]
  %row = phi ptr [ %first, %entry ], [ %new.row, %advance ]
  %start = phi i32 [ 0, %entry ], [ %end, %advance ]
  %len = call i32 @jeandle.arraylength(ptr %row)
  %bound = call i32 @llvm.umax.i32(i32 %len, i32 %start)
  br label %inner

inner:
  %i = phi i32 [ %start, %batch ], [ %next, %body ]
  %ok = icmp ult i32 %i, %bound
  br i1 %ok, label %body, label %fail

body:
  call void @consume(ptr %row, i32 %i)
  %next = add nsw i32 %i, 1
  %done = icmp eq i32 %next, %end
  br i1 %done, label %batch.exit, label %inner

batch.exit:
  %more = icmp slt i32 %end, %width
  br i1 %more, label %advance, label %exit

advance:
  %remaining = sub i32 %width, %end
  %chunk = call i32 @llvm.umin.i32(i32 %remaining, i32 256)
  %sum = add i32 %end, %chunk
  %new.row = call ptr @reload()
  %inc = add nsw i32 %end, 1
  %new.end = call i32 @llvm.smax.i32(i32 %sum, i32 %inc)
  br label %batch

fail:
  ret i32 %i

exit:
  ret i32 -1
}

!java-method-compilation = !{}
