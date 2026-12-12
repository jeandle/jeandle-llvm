; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -pass-remarks-missed=jeandle-affine-check-versioning -disable-output %s 2>&1 | FileCheck %s
; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -disable-output %s 2>%t.err
; RUN: test ! -s %t.err
; CHECK: requires a constant nonzero controller step

declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) noundef) nounwind willreturn memory(read)
declare i32 @llvm.experimental.deoptimize.i32(...)
declare void @effect(i32)

define i32 @dynamic_controller(ptr addrspace(1) noundef nonnull %a, i32 noundef %end, i32 noundef %offset, i32 noundef %scale, i32 noundef %controllerstep) {
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %scaled = mul i32 %i, %scale
  %index = add i32 %scaled, %offset
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail, !prof !0
body:
  call void @effect(i32 %index)
  %next = add i32 %i, %controllerstep
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %i, i32 %index) ]
  ret i32 %r
exit:
  ret i32 42
}
!0 = !{!"branch_weights", i32 1048575, i32 1}
!java-method-compilation = !{}
