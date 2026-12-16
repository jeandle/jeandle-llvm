; RUN: opt -passes='jeandle-array-length-optimization' -verify-each -S %s | FileCheck %s

declare i32 @jeandle.arraylength(ptr addrspace(1)) nounwind

define i32 @correlated(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, i1 noundef %c) {
; CHECK-LABEL: define i32 @correlated(
; CHECK: %la = call i32 @jeandle.arraylength
; CHECK: %lb = call i32 @jeandle.arraylength
; CHECK: select i1 %c, i32 %la, i32 %lb
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %array = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %array)
  ret i32 %again
}

define i32 @nested(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, ptr addrspace(1) noundef %d, i1 noundef %c, i1 noundef %e) {
; CHECK-LABEL: define i32 @nested(
; CHECK: %ld = call i32 @jeandle.arraylength
; CHECK: select i1 %c, i32 %la, i32 %lb
; CHECK: select i1 %e, i32
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %ld = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %d)
  %ab = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %array = select i1 %e, ptr addrspace(1) %ab, ptr addrspace(1) %d
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %array)
  ret i32 %again
}

; Failure must not leave a partially constructed integer select.
define i32 @missing_arm(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, ptr addrspace(1) noundef %d, i1 noundef %c, i1 noundef %e) {
; CHECK-LABEL: define i32 @missing_arm(
; CHECK: %lb = call i32 @jeandle.arraylength
; CHECK-NOT: select i1 {{.*}}, i32
; CHECK: %again = call i32 @jeandle.arraylength
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %ab = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %array = select i1 %e, ptr addrspace(1) %ab, ptr addrspace(1) %d
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %array)
  ret i32 %again
}

; A different condition cannot establish equality with the user's bound.
define i1 @different_condition(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, i1 noundef %c, i1 noundef %d) {
; CHECK-LABEL: define i1 @different_condition(
; CHECK: %bound = select i1 %d, i32 %la, i32 %lb
; CHECK: select i1 %c, i32 %la, i32 %lb
; CHECK: icmp eq i32
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %array = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %bound = select i1 %d, i32 %la, i32 %lb
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %array)
  %eq = icmp eq i32 %again, %bound
  ret i1 %eq
}

; Independent freezes choose independently, even for the same undef input.
define i1 @independent_choices(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, i1 %c) {
; CHECK-LABEL: define i1 @independent_choices(
; CHECK: %c1 = freeze i1 %c
; CHECK: %c2 = freeze i1 %c
; CHECK: %bound = select i1 %c2, i32 %la, i32 %lb
; CHECK: select i1 %c1, i32 %la, i32 %lb
; CHECK: icmp eq i32
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %c1 = freeze i1 %c
  %c2 = freeze i1 %c
  %array = select i1 %c1, ptr addrspace(1) %a, ptr addrspace(1) %b
  %bound = select i1 %c2, i32 %la, i32 %lb
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %array)
  %eq = icmp eq i32 %again, %bound
  ret i1 %eq
}

; The call's noundef operand does not establish a stable undef condition.
define i32 @undefined_choice(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, i1 %c) {
; CHECK-LABEL: define i32 @undefined_choice(
; CHECK: %again = call i32 @jeandle.arraylength
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %array = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %array)
  ret i32 %again
}


; The receiver graph has a fixed depth budget, with no partial materialization.
define i32 @deep_selects(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, i1 noundef %c) {
; CHECK-LABEL: define i32 @deep_selects(
; CHECK: %lb = call i32 @jeandle.arraylength
; CHECK-NOT: select i1 {{.*}}, i32
; CHECK: %again = call i32 @jeandle.arraylength
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %s0 = select i1 %c, ptr addrspace(1) %b, ptr addrspace(1) %a
  %s1 = select i1 %c, ptr addrspace(1) %s0, ptr addrspace(1) %a
  %s2 = select i1 %c, ptr addrspace(1) %s1, ptr addrspace(1) %a
  %s3 = select i1 %c, ptr addrspace(1) %s2, ptr addrspace(1) %a
  %s4 = select i1 %c, ptr addrspace(1) %s3, ptr addrspace(1) %a
  %s5 = select i1 %c, ptr addrspace(1) %s4, ptr addrspace(1) %a
  %s6 = select i1 %c, ptr addrspace(1) %s5, ptr addrspace(1) %a
  %s7 = select i1 %c, ptr addrspace(1) %s6, ptr addrspace(1) %a
  %s8 = select i1 %c, ptr addrspace(1) %s7, ptr addrspace(1) %a
  %s9 = select i1 %c, ptr addrspace(1) %s8, ptr addrspace(1) %a
  %s10 = select i1 %c, ptr addrspace(1) %s9, ptr addrspace(1) %a
  %s11 = select i1 %c, ptr addrspace(1) %s10, ptr addrspace(1) %a
  %s12 = select i1 %c, ptr addrspace(1) %s11, ptr addrspace(1) %a
  %s13 = select i1 %c, ptr addrspace(1) %s12, ptr addrspace(1) %a
  %s14 = select i1 %c, ptr addrspace(1) %s13, ptr addrspace(1) %a
  %s15 = select i1 %c, ptr addrspace(1) %s14, ptr addrspace(1) %a
  %s16 = select i1 %c, ptr addrspace(1) %s15, ptr addrspace(1) %a
  %s17 = select i1 %c, ptr addrspace(1) %s16, ptr addrspace(1) %a
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %s17)
  ret i32 %again
}

!java-method-compilation = !{}

; A shared arm at two depths, reused again below the first length read.
; Check before a subsequent CSE pass could hide duplicate materialization.
define i32 @diamond(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b,
                    i1 noundef %c, i1 noundef %d, i1 noundef %e, i1 noundef %f) {
; CHECK-LABEL: define i32 @diamond(
; CHECK: [[AB:%.*]] = select i1 %c, i32 %la, i32 %lb
; CHECK-NEXT: [[LEFT:%.*]] = select i1 %d, i32 [[AB]], i32 %la
; CHECK-NEXT: [[ROOT:%.*]] = select i1 %e, i32 [[LEFT]], i32 [[AB]]
; CHECK: again:
; CHECK-NEXT: [[OTHER:%.*]] = select i1 %f, i32 [[AB]], i32 [[LEFT]]
; CHECK-NEXT: %sum = add i32 [[ROOT]], [[OTHER]]
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) %b)
  %ab = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %left = select i1 %d, ptr addrspace(1) %ab, ptr addrspace(1) %a
  %root = select i1 %e, ptr addrspace(1) %left, ptr addrspace(1) %ab
  %other = select i1 %f, ptr addrspace(1) %ab, ptr addrspace(1) %left
  %x = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %root)
  br label %again
again:
  %y = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %other)
  %sum = add i32 %x, %y
  ret i32 %sum
}
