; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S %s | FileCheck %s

declare i32 @llvm.experimental.deoptimize.i32(...)
declare void @effect(i32, i32)

define i32 @constant_offsets(i32 noundef %end, i32 noundef %start, i32 noundef %scale, i32 noundef %rawlength, i32 noundef %rawother) {
; CHECK-LABEL: define i32 @constant_offsets(
; CHECK: loop.affine.check:
; CHECK-COUNT-2: icmp ult
; CHECK-NOT: icmp ult
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %xok.affine.slow = icmp ult
; CHECK: %yok.affine.slow = icmp ult
; CHECK: loop:
; CHECK: %both.affine = and i1 true, true
entry:
  %length = and i32 %rawlength, 2147483647
  %otherlength = and i32 %rawother, 2147483647
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %x = mul i32 %i, 3
  %y = add i32 %x, 2
  %xok = icmp ult i32 %x, %length
  %yok = icmp ult i32 %y, %length
  %both = and i1 %xok, %yok
  br i1 %both, label %body, label %fail
body:
  call void @effect(i32 %x, i32 %y)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %i, i32 %x, i32 %y) ]
  ret i32 %r
exit:
  ret i32 42
}

define i32 @negative_step(i32 noundef %end, i32 noundef %start, i32 noundef %scale, i32 noundef %rawlength, i32 noundef %rawother) {
; CHECK-LABEL: define i32 @negative_step(
; CHECK: loop.affine.check:
; CHECK-COUNT-2: icmp ult
; CHECK-NOT: icmp ult
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %xok.affine.slow = icmp ult
; CHECK: %yok.affine.slow = icmp ult
; CHECK: loop:
; CHECK: %both.affine = and i1 true, true
entry:
  %length = and i32 %rawlength, 2147483647
  %otherlength = and i32 %rawother, 2147483647
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 100, %preheader ], [ %next, %body ]
  %x = mul i32 %i, -3
  %y = add i32 %x, 2
  %xok = icmp ult i32 %x, %length
  %yok = icmp ult i32 %y, %length
  %both = and i1 %xok, %yok
  br i1 %both, label %body, label %fail
body:
  call void @effect(i32 %x, i32 %y)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %i, i32 %x, i32 %y) ]
  ret i32 %r
exit:
  ret i32 42
}

define i32 @dynamic_step(i32 noundef %end, i32 noundef %start, i32 noundef %scale, i32 noundef %rawlength, i32 noundef %rawother) {
; CHECK-LABEL: define i32 @dynamic_step(
; CHECK: loop.affine.check:
; CHECK-COUNT-2: icmp ult
; CHECK-NOT: icmp ult
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %xok.affine.slow = icmp ult
; CHECK: %yok.affine.slow = icmp ult
; CHECK: loop:
; CHECK: %both.affine = and i1 true, true
entry:
  %length = and i32 %rawlength, 2147483647
  %otherlength = and i32 %rawother, 2147483647
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %x = mul i32 %i, %scale
  %y = add i32 %x, 2
  %xok = icmp ult i32 %x, %length
  %yok = icmp ult i32 %y, %length
  %both = and i1 %xok, %yok
  br i1 %both, label %body, label %fail
body:
  call void @effect(i32 %x, i32 %y)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %i, i32 %x, i32 %y) ]
  ret i32 %r
exit:
  ret i32 42
}

define i32 @different_lengths(i32 noundef %end, i32 noundef %start, i32 noundef %scale, i32 noundef %rawlength, i32 noundef %rawother) {
; CHECK-LABEL: define i32 @different_lengths(
; CHECK: loop.affine.check:
; CHECK-COUNT-4: icmp ult
; CHECK-NOT: icmp ult
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %xok.affine.slow = icmp ult
; CHECK: %yok.affine.slow = icmp ult
; CHECK: loop:
; CHECK: %both.affine = and i1 true, true
entry:
  %length = and i32 %rawlength, 2147483647
  %otherlength = and i32 %rawother, 2147483647
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %x = mul i32 %i, 3
  %y = add i32 %x, 2
  %xok = icmp ult i32 %x, %length
  %yok = icmp ult i32 %y, %otherlength
  %both = and i1 %xok, %yok
  br i1 %both, label %body, label %fail
body:
  call void @effect(i32 %x, i32 %y)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %i, i32 %x, i32 %y) ]
  ret i32 %r
exit:
  ret i32 42
}

define i32 @wrapped_start(i32 noundef %end, i32 noundef %start, i32 noundef %scale, i32 noundef %rawlength, i32 noundef %rawother) {
; CHECK-LABEL: define i32 @wrapped_start(
; CHECK: loop.affine.check:
; CHECK-COUNT-4: icmp ult
; CHECK-NOT: icmp ult
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %xok.affine.slow = icmp ult
; CHECK: %yok.affine.slow = icmp ult
; CHECK: loop:
; CHECK: %both.affine = and i1 true, true
entry:
  %length = and i32 %rawlength, 2147483647
  %otherlength = and i32 %rawother, 2147483647
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %x = mul i32 %i, 3
  %y = add i32 %x, 2
  %xok = icmp ult i32 %x, %length
  %yok = icmp ult i32 %y, %length
  %both = and i1 %xok, %yok
  br i1 %both, label %body, label %fail
body:
  call void @effect(i32 %x, i32 %y)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %i, i32 %x, i32 %y) ]
  ret i32 %r
exit:
  ret i32 42
}

define i32 @bounded_start(i32 noundef %end, i32 noundef %rawstart, i32 noundef %scale, i32 noundef %rawlength, i32 noundef %rawother) {
; CHECK-LABEL: define i32 @bounded_start(
; CHECK: loop.affine.check:
; CHECK-COUNT-2: icmp ult
; CHECK-NOT: icmp ult
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; CHECK: %xok.affine.slow = icmp ult
; CHECK: %yok.affine.slow = icmp ult
; CHECK: loop:
; CHECK: %both.affine = and i1 true, true
entry:
  %start = and i32 %rawstart, 255
  %length = and i32 %rawlength, 2147483647
  %otherlength = and i32 %rawother, 2147483647
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %start, %preheader ], [ %next, %body ]
  %x = mul i32 %i, 1
  %y = add i32 %x, 2
  %xok = icmp ult i32 %x, %length
  %yok = icmp ult i32 %y, %length
  %both = and i1 %xok, %yok
  br i1 %both, label %body, label %fail
body:
  call void @effect(i32 %x, i32 %y)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %i, i32 %x, i32 %y) ]
  ret i32 %r
exit:
  ret i32 42
}

!java-method-compilation = !{}
