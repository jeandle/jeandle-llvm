; RUN: opt -passes=jeandle-check-optimization -jeandle-affine-check-versioning=false -verify-each -S %s | FileCheck %s
declare i32 @llvm.smin.i32(i32, i32)
declare void @consume(i32)
declare i32 @llvm.experimental.deoptimize.i32(...)
!java-method-compilation = !{}

define i32 @safe(i32 noundef range(i32 0, -2147483648) %len, i32 noundef %end, i32 noundef %step) {
; CHECK-LABEL: @safe(
; CHECK-NOT: call i32 (...) @llvm.experimental.deoptimize.i32
; CHECK: }
entry:
  %fits = icmp ult i32 %step, 1025
  %positive = icmp sgt i32 %step, 0
  %ok = and i1 %fits, %positive
  br i1 %ok, label %bound, label %exit
bound:
  %min = call i32 @llvm.smin.i32(i32 %len, i32 %end)
  %limit = call i32 @llvm.smin.i32(i32 %min, i32 1000000)
  %enter = icmp sgt i32 %min, 0
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %bound ], [ %next, %body ]
  %test = icmp ult i32 %i, %len
  br i1 %test, label %body, label %bad
body:
  call void @consume(i32 %i)
  %next = add i32 %i, %step
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
bad:
  %ret = call i32 (...) @llvm.experimental.deoptimize.i32() [ "deopt"(i32 %i) ]
  ret i32 %ret
exit:
  ret i32 0
}

define i32 @wrap(i32 noundef range(i32 0, -2147483648) %len, i32 noundef %end, i32 noundef %step) {
; CHECK-LABEL: @wrap(
; CHECK: call i32 (...) @llvm.experimental.deoptimize.i32
; CHECK: ret i32
entry:
  %fits = icmp ult i32 %step, 1025
  %positive = icmp sgt i32 %step, 0
  %ok = and i1 %fits, %positive
  br i1 %ok, label %bound, label %exit
bound:
  %min = call i32 @llvm.smin.i32(i32 %len, i32 %end)
  %limit = call i32 @llvm.smin.i32(i32 %min, i32 2147483647)
  %enter = icmp sgt i32 %min, 0
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %bound ], [ %next, %body ]
  %test = icmp ult i32 %i, %len
  br i1 %test, label %body, label %bad
body:
  call void @consume(i32 %i)
  %next = add i32 %i, %step
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit
bad:
  %ret = call i32 (...) @llvm.experimental.deoptimize.i32() [ "deopt"(i32 %i) ]
  ret i32 %ret
exit:
  ret i32 0
}
