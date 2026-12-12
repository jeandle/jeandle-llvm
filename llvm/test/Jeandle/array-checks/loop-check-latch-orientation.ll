; REQUIRES: native
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s -o %t
; RUN: FileCheck %s < %t
; RUN: lli %s
; RUN: lli %t
;
; Only continuation on inequality can use an ordered unit-step latch proof.
; Exercise both steps, predicates, successor orientations and operand orders.
; The volatile effect count also checks semantics through the production pass.
; A fifth effect exits immediately, bounding an incorrectly extended loop.

@counter = global i32 0
@array = addrspace(1) global [128 x i32] zeroinitializer

declare void @exit(i32) noreturn

define void @effect(i32 %length) {
entry:
  %old = load volatile i32, ptr @counter
  %new = add i32 %old, 1
  store volatile i32 %new, ptr @counter
  %cap = icmp eq i32 %new, 5
  br i1 %cap, label %stop, label %done
stop:
  call void @exit(i32 99)
  unreachable
done:
  ret void
}

define noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull %a) nounwind willreturn memory(argmem: read) {
  ret i32 128
}

; CHECK-LABEL: define i32 @inc_eq_true(
; CHECK-NOT: check.latch
; CHECK: icmp {{eq|ne}} i32
define i32 @inc_eq_true(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp uge i32 %n, 1
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, 1
  %cont = icmp eq i32 %next, %n
  br i1 %cont, label %loop, label %exit
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @inc_eq_true_swapped(
; CHECK-NOT: check.latch
; CHECK: icmp {{eq|ne}} i32
define i32 @inc_eq_true_swapped(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp uge i32 %n, 1
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, 1
  %cont = icmp eq i32 %n, %next
  br i1 %cont, label %loop, label %exit
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @inc_eq_false(
; CHECK: %check.latch{{.*}} = icmp u{{lt|ge}} i32
define i32 @inc_eq_false(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp uge i32 %n, 1
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, 1
  %cont = icmp eq i32 %next, %n
  br i1 %cont, label %exit, label %loop
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @inc_eq_false_swapped(
; CHECK: %check.latch{{.*}} = icmp u{{lt|ge}} i32
define i32 @inc_eq_false_swapped(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp uge i32 %n, 1
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, 1
  %cont = icmp eq i32 %n, %next
  br i1 %cont, label %exit, label %loop
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @inc_ne_true(
; CHECK: %check.latch{{.*}} = icmp u{{lt|ge}} i32
define i32 @inc_ne_true(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp uge i32 %n, 1
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, 1
  %cont = icmp ne i32 %next, %n
  br i1 %cont, label %loop, label %exit
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @inc_ne_true_swapped(
; CHECK: %check.latch{{.*}} = icmp u{{lt|ge}} i32
define i32 @inc_ne_true_swapped(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp uge i32 %n, 1
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, 1
  %cont = icmp ne i32 %n, %next
  br i1 %cont, label %loop, label %exit
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @inc_ne_false(
; CHECK-NOT: check.latch
; CHECK: icmp {{eq|ne}} i32
define i32 @inc_ne_false(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp uge i32 %n, 1
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, 1
  %cont = icmp ne i32 %next, %n
  br i1 %cont, label %exit, label %loop
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @inc_ne_false_swapped(
; CHECK-NOT: check.latch
; CHECK: icmp {{eq|ne}} i32
define i32 @inc_ne_false_swapped(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp uge i32 %n, 1
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, 1
  %cont = icmp ne i32 %n, %next
  br i1 %cont, label %exit, label %loop
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @dec_eq_true(
; CHECK-NOT: check.latch
; CHECK: icmp {{eq|ne}} i32
define i32 @dec_eq_true(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp ule i32 %n, 3
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [4, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, -1
  %cont = icmp eq i32 %next, %n
  br i1 %cont, label %loop, label %exit
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @dec_eq_true_swapped(
; CHECK-NOT: check.latch
; CHECK: icmp {{eq|ne}} i32
define i32 @dec_eq_true_swapped(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp ule i32 %n, 3
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [4, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, -1
  %cont = icmp eq i32 %n, %next
  br i1 %cont, label %loop, label %exit
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @dec_eq_false(
; CHECK: %check.latch{{.*}} = icmp u{{gt|le}} i32
define i32 @dec_eq_false(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp ule i32 %n, 3
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [4, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, -1
  %cont = icmp eq i32 %next, %n
  br i1 %cont, label %exit, label %loop
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @dec_eq_false_swapped(
; CHECK: %check.latch{{.*}} = icmp u{{gt|le}} i32
define i32 @dec_eq_false_swapped(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp ule i32 %n, 3
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [4, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, -1
  %cont = icmp eq i32 %n, %next
  br i1 %cont, label %exit, label %loop
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @dec_ne_true(
; CHECK: %check.latch{{.*}} = icmp u{{gt|le}} i32
define i32 @dec_ne_true(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp ule i32 %n, 3
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [4, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, -1
  %cont = icmp ne i32 %next, %n
  br i1 %cont, label %loop, label %exit
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @dec_ne_true_swapped(
; CHECK: %check.latch{{.*}} = icmp u{{gt|le}} i32
define i32 @dec_ne_true_swapped(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp ule i32 %n, 3
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [4, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, -1
  %cont = icmp ne i32 %n, %next
  br i1 %cont, label %loop, label %exit
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @dec_ne_false(
; CHECK-NOT: check.latch
; CHECK: icmp {{eq|ne}} i32
define i32 @dec_ne_false(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp ule i32 %n, 3
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [4, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, -1
  %cont = icmp ne i32 %next, %n
  br i1 %cont, label %exit, label %loop
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

; CHECK-LABEL: define i32 @dec_ne_false_swapped(
; CHECK-NOT: check.latch
; CHECK: icmp {{eq|ne}} i32
define i32 @dec_ne_false_swapped(i32 noundef %n, ptr addrspace(1) noundef nonnull %a) {
entry:
  %ok = icmp ule i32 %n, 3
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [4, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @effect(i32 %length)
  %next = add i32 %iv, -1
  %cont = icmp ne i32 %n, %next
  br i1 %cont, label %exit, label %loop
exit:
  %count = load volatile i32, ptr @counter
  ret i32 %count
}

define i32 @main() {
entry:
  store volatile i32 0, ptr @counter
  %r0 = call i32 @inc_eq_true(i32 1, ptr addrspace(1) @array)
  %ok0 = icmp eq i32 %r0, 2
  store volatile i32 0, ptr @counter
  %r1 = call i32 @inc_eq_true_swapped(i32 1, ptr addrspace(1) @array)
  %ok1 = icmp eq i32 %r1, 2
  %all1 = and i1 %ok0, %ok1
  store volatile i32 0, ptr @counter
  %r2 = call i32 @inc_eq_false(i32 1, ptr addrspace(1) @array)
  %ok2 = icmp eq i32 %r2, 1
  %all2 = and i1 %all1, %ok2
  store volatile i32 0, ptr @counter
  %r3 = call i32 @inc_eq_false_swapped(i32 1, ptr addrspace(1) @array)
  %ok3 = icmp eq i32 %r3, 1
  %all3 = and i1 %all2, %ok3
  store volatile i32 0, ptr @counter
  %r4 = call i32 @inc_ne_true(i32 1, ptr addrspace(1) @array)
  %ok4 = icmp eq i32 %r4, 1
  %all4 = and i1 %all3, %ok4
  store volatile i32 0, ptr @counter
  %r5 = call i32 @inc_ne_true_swapped(i32 1, ptr addrspace(1) @array)
  %ok5 = icmp eq i32 %r5, 1
  %all5 = and i1 %all4, %ok5
  store volatile i32 0, ptr @counter
  %r6 = call i32 @inc_ne_false(i32 1, ptr addrspace(1) @array)
  %ok6 = icmp eq i32 %r6, 2
  %all6 = and i1 %all5, %ok6
  store volatile i32 0, ptr @counter
  %r7 = call i32 @inc_ne_false_swapped(i32 1, ptr addrspace(1) @array)
  %ok7 = icmp eq i32 %r7, 2
  %all7 = and i1 %all6, %ok7
  store volatile i32 0, ptr @counter
  %r8 = call i32 @dec_eq_true(i32 3, ptr addrspace(1) @array)
  %ok8 = icmp eq i32 %r8, 2
  %all8 = and i1 %all7, %ok8
  store volatile i32 0, ptr @counter
  %r9 = call i32 @dec_eq_true_swapped(i32 3, ptr addrspace(1) @array)
  %ok9 = icmp eq i32 %r9, 2
  %all9 = and i1 %all8, %ok9
  store volatile i32 0, ptr @counter
  %r10 = call i32 @dec_eq_false(i32 3, ptr addrspace(1) @array)
  %ok10 = icmp eq i32 %r10, 1
  %all10 = and i1 %all9, %ok10
  store volatile i32 0, ptr @counter
  %r11 = call i32 @dec_eq_false_swapped(i32 3, ptr addrspace(1) @array)
  %ok11 = icmp eq i32 %r11, 1
  %all11 = and i1 %all10, %ok11
  store volatile i32 0, ptr @counter
  %r12 = call i32 @dec_ne_true(i32 3, ptr addrspace(1) @array)
  %ok12 = icmp eq i32 %r12, 1
  %all12 = and i1 %all11, %ok12
  store volatile i32 0, ptr @counter
  %r13 = call i32 @dec_ne_true_swapped(i32 3, ptr addrspace(1) @array)
  %ok13 = icmp eq i32 %r13, 1
  %all13 = and i1 %all12, %ok13
  store volatile i32 0, ptr @counter
  %r14 = call i32 @dec_ne_false(i32 3, ptr addrspace(1) @array)
  %ok14 = icmp eq i32 %r14, 2
  %all14 = and i1 %all13, %ok14
  store volatile i32 0, ptr @counter
  %r15 = call i32 @dec_ne_false_swapped(i32 3, ptr addrspace(1) @array)
  %ok15 = icmp eq i32 %r15, 2
  %all15 = and i1 %all14, %ok15
  %status = select i1 %all15, i32 0, i32 1
  ret i32 %status
}

!java-method-compilation = !{}
