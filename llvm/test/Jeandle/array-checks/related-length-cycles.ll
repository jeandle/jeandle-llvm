; RUN: opt -passes='jeandle-array-length-optimization' -verify-each -S %s | FileCheck %s --check-prefix=RAW
; RUN: opt -passes='loop-simplify,lcssa,jeandle-array-length-optimization,verify<loops>' -verify-each -S %s | FileCheck %s

declare i32 @jeandle.arraylength(ptr addrspace(1)) nounwind
declare void @effect(i32)

define i32 @guarded_equal(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, ptr addrspace(1) noundef %unknown, i1 noundef %which, i1 %more) {
; CHECK-LABEL: define i32 @guarded_equal(
; CHECK: %la = call i32 @jeandle.arraylength
; CHECK: %lb = call i32 @jeandle.arraylength
; CHECK: loop:
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: call void @effect(i32 {{8|%la}})
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %onlya = icmp eq i32 %la, 8
  %eqb = icmp eq i32 %lb, 8
  %both = and i1 %onlya, %eqb
  br i1 %both, label %loop, label %exit
loop:
  %cur = phi ptr addrspace(1) [ %a, %entry ], [ %swap, %loop ]
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %cur)
  call void @effect(i32 %again)
  %swap = select i1 %which, ptr addrspace(1) %b, ptr addrspace(1) %cur
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}

define i32 @self_reference(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, ptr addrspace(1) noundef %unknown, i1 noundef %which, i1 %more) {
; CHECK-LABEL: define i32 @self_reference(
; CHECK: %la = call i32 @jeandle.arraylength
; CHECK: %lb = call i32 @jeandle.arraylength
; CHECK: loop:
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: call void @effect(i32 {{8|%la}})
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %onlya = icmp eq i32 %la, 8
  %eqb = icmp eq i32 %lb, 8
  %both = and i1 %onlya, %eqb
  br i1 %both, label %loop, label %exit
loop:
  %cur = phi ptr addrspace(1) [ %a, %entry ], [ %cur, %loop ]
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %cur)
  call void @effect(i32 %again)
  %swap = select i1 %which, ptr addrspace(1) %b, ptr addrspace(1) %cur
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}

define i32 @different_lengths(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, ptr addrspace(1) noundef %unknown, i1 noundef %which, i1 %more) {
; CHECK-LABEL: define i32 @different_lengths(
; CHECK: %la = call i32 @jeandle.arraylength
; CHECK: %lb = call i32 @jeandle.arraylength
; CHECK: loop:
; CHECK: %again = call i32 @jeandle.arraylength
; CHECK: call void @effect(i32 %again)
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %onlya = icmp eq i32 %la, 8
  %eqb = icmp eq i32 %lb, 8
  %both = and i1 %onlya, %eqb
  br i1 %onlya, label %loop, label %exit
loop:
  %cur = phi ptr addrspace(1) [ %a, %entry ], [ %swap, %loop ]
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %cur)
  call void @effect(i32 %again)
  %swap = select i1 %which, ptr addrspace(1) %b, ptr addrspace(1) %cur
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}

define i32 @unknown_source(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, ptr addrspace(1) noundef %unknown, i1 noundef %which, i1 %more) {
; CHECK-LABEL: define i32 @unknown_source(
; CHECK: %la = call i32 @jeandle.arraylength
; CHECK: %lb = call i32 @jeandle.arraylength
; CHECK: loop:
; CHECK: %again = call i32 @jeandle.arraylength
; CHECK: call void @effect(i32 %again)
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %onlya = icmp eq i32 %la, 8
  %eqb = icmp eq i32 %lb, 8
  %both = and i1 %onlya, %eqb
  br i1 %both, label %loop, label %exit
loop:
  %cur = phi ptr addrspace(1) [ %a, %entry ], [ %unknown, %loop ]
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %cur)
  call void @effect(i32 %again)
  %swap = select i1 %which, ptr addrspace(1) %b, ptr addrspace(1) %cur
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}

; Every PHI in a mutual cycle must have all of its outside sources certified.
define i32 @mutual(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, i1 %more) {
; CHECK-LABEL: define i32 @mutual(
; CHECK: loop:
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: call void @effect(i32 {{8|%la}})
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %bad.a = icmp ne i32 %la, 8
  %bad.b = icmp ne i32 %lb, 8
  %bad = or i1 %bad.a, %bad.b
  br i1 %bad, label %exit, label %loop
loop:
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %q, %loop ]
  %q = phi ptr addrspace(1) [ %b, %entry ], [ %p, %loop ]
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %p)
  call void @effect(i32 %again)
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}

; Multiple latches do not provide a shortcut around an unknown source.
define i32 @multi_latch(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, i1 noundef %which, i1 %more) {
; CHECK-LABEL: define i32 @multi_latch(
; CHECK: loop:
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: call void @effect(i32 8)
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %ca = icmp eq i32 %la, 8
  br i1 %ca, label %guard.b, label %exit
guard.b:
  %cb = icmp eq i32 %lb, 8
  br i1 %cb, label %loop, label %exit
loop:
  %cur = phi ptr addrspace(1) [ %a, %guard.b ], [ %b, %left ], [ %cur, %right ]
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %cur)
  call void @effect(i32 %again)
  br i1 %which, label %left, label %right
left:
  br i1 %more, label %loop, label %exit
right:
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}

; A fresh reference-slot load may designate a different object on each trip.
define i32 @fresh_load(ptr addrspace(1) noundef %a, ptr %slot, i1 %more) {
; CHECK-LABEL: define i32 @fresh_load(
; CHECK: loop:
; CHECK: %again = call i32 @jeandle.arraylength
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  br label %loop
loop:
  %cur = phi ptr addrspace(1) [ %a, %entry ], [ %fresh, %loop ]
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %cur)
  call void @effect(i32 %again)
  %fresh = load ptr addrspace(1), ptr %slot, !noundef !0
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}

; The noundef use cannot turn a potentially poison backedge into length evidence.
define i32 @poison_cycle(ptr addrspace(1) noundef %a, i1 %more) {
; RAW-LABEL: define i32 @poison_cycle(
; RAW: loop:
; RAW: %again = call i32 @jeandle.arraylength
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  br label %loop
loop:
  %cur = phi ptr addrspace(1) [ %a, %entry ], [ poison, %loop ]
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %cur)
  call void @effect(i32 %again)
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}

; Irreducible cycles have no LoopInfo invariant scope and remain conservative.
define i32 @irreducible(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b, i1 noundef %which, i1 %more) {
; RAW-LABEL: define i32 @irreducible(
; RAW: use:
; RAW-NEXT: %again = call i32 @jeandle.arraylength
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %b)
  %ca = icmp eq i32 %la, 8
  %cb = icmp eq i32 %lb, 8
  %both = and i1 %ca, %cb
  br i1 %both, label %choose, label %exit
choose:
  br i1 %which, label %left, label %right
left:
  %p = phi ptr addrspace(1) [ %a, %choose ], [ %q, %right ]
  br label %right
right:
  %q = phi ptr addrspace(1) [ %b, %choose ], [ %p, %left ]
  br i1 %more, label %left, label %use
use:
  %again = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %q)
  ret i32 %again
exit:
  ret i32 0
}

!0 = !{}
!java-method-compilation = !{}
