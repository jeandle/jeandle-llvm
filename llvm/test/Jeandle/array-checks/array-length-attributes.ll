; RUN: opt -passes=jeandle-array-length-optimization -jeandle-vm-callback-log=%S/Inputs/length-type.cblog -verify-each -S %s | FileCheck %s
; RUN: opt -passes=jeandle-array-length-optimization,instcombine -jeandle-vm-callback-log=%S/Inputs/length-type.cblog -verify-each -S %s | FileCheck %s --check-prefix=COMBINE

declare i32 @jeandle.arraylength(ptr addrspace(1)) nounwind
declare void @use(i32)

; The array can be empty when the loop skips the read. The caller guarantees
; a narrower length and stronger alignment only on the taken path.
define i1 @conditional(ptr addrspace(1) noundef nonnull "java-klass"="101" %a, i32 %n, i1 %read) {
; CHECK-LABEL: define i1 @conditional(
; CHECK: entry:
; CHECK-NEXT: %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a){{$}}
; CHECK: call void @use(i32 %len)
; CHECK: exit:
; CHECK-NEXT: %empty = icmp eq i32 %len, 0
; COMBINE-LABEL: define i1 @conditional(
; COMBINE: %len = call {{.*}}@jeandle.arraylength
; COMBINE: %empty = icmp eq i32 %len, 0
; COMBINE: ret i1 %empty
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  br i1 %read, label %then, label %latch
then:
  %len = call noundef range(i32 1, 10) i32 @jeandle.arraylength(ptr addrspace(1) noundef align 64 dereferenceable(128) %a), !alias.scope !0
  call void @use(i32 %len)
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  %actual = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %empty = icmp eq i32 %actual, 0
  ret i1 %empty
}

; An unused result may be poison without affecting the next length read.
define i1 @direct(ptr addrspace(1) noundef %a) {
; CHECK-LABEL: define i1 @direct(
; CHECK: %actual = call i32 @jeandle.arraylength
; CHECK: %empty = icmp eq i32 %actual, 0
; COMBINE-LABEL: define i1 @direct(
; COMBINE: icmp eq i32 %actual, 0
  %unused = call range(i32 1, 10) i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %actual = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %empty = icmp eq i32 %actual, 0
  ret i1 %empty
}

; A predecessor carrying range metadata cannot supply the merged length.
define i1 @merged(ptr addrspace(1) noundef %a, i1 %c) {
; CHECK-LABEL: define i1 @merged(
; CHECK: join:
; CHECK-NEXT: %actual = call i32 @jeandle.arraylength
; CHECK: %empty = icmp eq i32 %actual, 0
entry:
  br i1 %c, label %left, label %right
left:
  %l = call i32 @jeandle.arraylength(ptr addrspace(1) %a), !range !3
  br label %join
right:
  %r = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  br label %join
join:
  %actual = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %empty = icmp eq i32 %actual, 0
  ret i1 %empty
}

; Hoisting a noreturn call would make even the path skipping it unreachable.
define void @conditional_noreturn(ptr addrspace(1) noundef nonnull "java-klass"="101" %a, i1 %skip) {
; CHECK-LABEL: define void @conditional_noreturn(
; CHECK: entry:
; CHECK-NEXT: br label %loop
; CHECK: read:
; CHECK-NEXT: %len = call i32 @jeandle.arraylength
entry:
  br label %loop
loop:
  br i1 %skip, label %exit, label %read
read:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a) noreturn
  br label %loop
exit:
  ret void
}

define i32 @tail(ptr addrspace(1) noundef %a) {
; CHECK-LABEL: define i32 @tail(
; CHECK: %last = musttail call i32 @jeandle.arraylength
; CHECK-NEXT: ret i32 %last
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %last = musttail call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  ret i32 %last
}

!java-method-compilation = !{}
!0 = !{!1}
!1 = distinct !{!1, !2}
!2 = distinct !{!2}
!3 = !{i32 1, i32 10}
