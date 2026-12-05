; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s --check-prefixes=CHECK,NEG
;
; LFTR can express the first failing range iteration as a separate equality
; exit. The check is executed on every backedge of the unit-step recurrence.

declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(read)
declare i32 @llvm.usub.sat.i32(i32, i32)
declare i32 @llvm.smin.i32(i32, i32)
declare i32 @llvm.experimental.deoptimize.i32(...)
declare void @observe(i32) nounwind

define i32 @equal_range(ptr addrspace(1) noundef nonnull %array, i32 noundef %offset, i32 noundef %n) "java-method" {
; CHECK-LABEL: define i32 @equal_range(
; CHECK: loop:
; CHECK-NOT: icmp
; CHECK: %v = load atomic i32
; CHECK-NOT: icmp
; CHECK: %[[CONT:.*]] = icmp {{[su](lt i32 %next, %[^ ]+|gt i32 %[^,]+, %next)}}
; CHECK-NEXT: br i1 %[[CONT]], label %loop, label %main.exit.selector
; CHECK: loop.postloop:
; CHECK: %[[CHECKED:.*]] = icmp ult i32 %i.postloop, %limit
; CHECK: br i1 %[[CHECKED]], label %body.postloop, label %fail
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %end = call i32 @llvm.smin.i32(i32 %n, i32 %length)
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  %limit = call i32 @llvm.usub.sat.i32(i32 %length, i32 %offset)
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %body]
  %sum = phi i32 [0, %preheader], [%added, %body]
  %index = add i32 %i, %offset
  %bad = icmp eq i32 %i, %limit
  br i1 %bad, label %fail, label %body, !prof !1
body:
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  %address = getelementptr i32, ptr addrspace(1) %base, i32 %index
  %v = load atomic i32, ptr addrspace(1) %address unordered, align 4, !noundef !0
  %added = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !2
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(i32 %i, i32 %sum, i32 %index)]
  ret i32 %d
exit:
  %result = phi i32 [0, %entry], [%added, %body]
  ret i32 %result
}

define i32 @conditional_range(ptr addrspace(1) noundef nonnull %array, i32 noundef %offset, i32 noundef %n) "java-method" {
; NEG-LABEL: define i32 @conditional_range(
; NEG: check:
; NEG: call void @observe
; NEG: %bad{{.*}} = icmp eq i32
; NEG: br i1 %bad{{.*}}, label %fail, label %body
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %end = call i32 @llvm.smin.i32(i32 %n, i32 %length)
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  %limit = call i32 @llvm.usub.sat.i32(i32 %length, i32 %offset)
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %body]
  %sum = phi i32 [0, %preheader], [%added, %body]
  %index = add i32 %i, %offset
  %lowbit = and i32 %i, 1
  %odd = icmp ne i32 %lowbit, 0
  br i1 %odd, label %check, label %body
check:
  call void @observe(i32 %i)
  %bad = icmp eq i32 %i, %limit
  br i1 %bad, label %fail, label %body, !prof !1
body:
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  %address = getelementptr i32, ptr addrspace(1) %base, i32 %index
  %v = load atomic i32, ptr addrspace(1) %address unordered, align 4, !noundef !0
  %added = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !2
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(i32 %i, i32 %sum, i32 %index)]
  ret i32 %d
exit:
  %result = phi i32 [0, %entry], [%added, %body]
  ret i32 %result
}

define i32 @stride_two(ptr addrspace(1) noundef nonnull %array, i32 noundef %offset, i32 noundef %n) "java-method" {
; NEG-LABEL: define i32 @stride_two(
; NEG: %bad{{.*}} = icmp eq i32
; NEG: br i1 %bad{{.*}}, label %fail, label %body
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %end = call i32 @llvm.smin.i32(i32 %n, i32 %length)
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  %limit = call i32 @llvm.usub.sat.i32(i32 %length, i32 %offset)
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %body]
  %sum = phi i32 [0, %preheader], [%added, %body]
  %index = add i32 %i, %offset
  %bad = icmp eq i32 %i, %limit
  br i1 %bad, label %fail, label %body, !prof !1
body:
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  %address = getelementptr i32, ptr addrspace(1) %base, i32 %index
  %v = load atomic i32, ptr addrspace(1) %address unordered, align 4, !noundef !0
  %added = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 2
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !2
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(i32 %i, i32 %sum, i32 %index)]
  ret i32 %d
exit:
  %result = phi i32 [0, %entry], [%added, %body]
  ret i32 %result
}

define i32 @unknown_start(ptr addrspace(1) noundef nonnull %array, i32 noundef %offset, i32 noundef %n, i32 noundef %start) "java-method" {
; NEG-LABEL: define i32 @unknown_start(
; NEG: %bad{{.*}} = icmp eq i32
; NEG: br i1 %bad{{.*}}, label %fail, label %body
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %end = call i32 @llvm.smin.i32(i32 %n, i32 %length)
  %enter = icmp slt i32 %start, %end
  br i1 %enter, label %preheader, label %exit
preheader:
  %limit = call i32 @llvm.usub.sat.i32(i32 %length, i32 %offset)
  br label %loop
loop:
  %i = phi i32 [%start, %preheader], [%next, %body]
  %sum = phi i32 [0, %preheader], [%added, %body]
  %index = add i32 %i, %offset
  %bad = icmp eq i32 %i, %limit
  br i1 %bad, label %fail, label %body, !prof !1
body:
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  %address = getelementptr i32, ptr addrspace(1) %base, i32 %index
  %v = load atomic i32, ptr addrspace(1) %address unordered, align 4, !noundef !0
  %added = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !2
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(i32 %i, i32 %sum, i32 %index)]
  ret i32 %d
exit:
  %result = phi i32 [0, %entry], [%added, %body]
  ret i32 %result
}

define i32 @ordinary_side_exit(ptr addrspace(1) noundef nonnull %array, i32 noundef %offset, i32 noundef %n) "java-method" {
; NEG-LABEL: define i32 @ordinary_side_exit(
; NEG: %bad{{.*}} = icmp eq i32
; NEG: br i1 %bad{{.*}}, label %{{.*}}, label %body
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %end = call i32 @llvm.smin.i32(i32 %n, i32 %length)
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %preheader, label %exit
preheader:
  %limit = call i32 @llvm.usub.sat.i32(i32 %length, i32 %offset)
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %body]
  %sum = phi i32 [0, %preheader], [%added, %body]
  %index = add i32 %i, %offset
  %bad = icmp eq i32 %i, %limit
  br i1 %bad, label %fail, label %body, !prof !1
body:
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  %address = getelementptr i32, ptr addrspace(1) %base, i32 %index
  %v = load atomic i32, ptr addrspace(1) %address unordered, align 4, !noundef !0
  %added = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 1
  %again = icmp slt i32 %next, %end
  br i1 %again, label %loop, label %exit, !prof !2
fail:
  ret i32 %sum
exit:
  %result = phi i32 [0, %entry], [%added, %body]
  ret i32 %result
}
!0 = !{}
!1 = !{!"branch_weights", i32 1, i32 1048575}
!2 = !{!"branch_weights", i32 40321, i32 639}
!java-method-compilation = !{}
