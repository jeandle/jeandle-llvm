; RUN: opt -passes='function(lower-atomic-oops),verify' -verify-each -S %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

; A freeze must make one choice shared by the extracted flag and the
; loop-carried aggregate, even when expansion reaches the freeze through a PHI.
define i1 @shared_freeze(ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %new, i1 %a, i1 %b) gc "hotspotgc" {
; CHECK-LABEL: define i1 @shared_freeze(
; CHECK: [[CX:%.*]] = cmpxchg ptr addrspace(1) %slot, i64 {{.*}} monotonic monotonic, align 8
; CHECK-NEXT: [[BITS:%.*]] = extractvalue { i64, i1 } [[CX]], 0
; CHECK-NEXT: [[OLD:%.*]] = inttoptr i64 [[BITS]] to ptr addrspace(1)
; CHECK-NEXT: [[OK:%.*]] = extractvalue { i64, i1 } [[CX]], 1
; CHECK: loop:
; CHECK-NEXT: %p.old = phi ptr addrspace(1) [ null, %entry ], [ [[NEXTOLD:%.*]], %loop ]
; CHECK-NEXT: %p.success = phi i1 [ poison, %entry ], [ [[NEXTOK:%.*]], %loop ]
; CHECK-NEXT: %i = phi i32
; CHECK-NEXT: %saved = phi i1 [ false, %entry ], [ [[FROZENOK:%.*]], %loop ]
; CHECK-NEXT: [[SELECTOLD:%.*]] = select i1 %a, ptr addrspace(1) %p.old, ptr addrspace(1) [[OLD]]
; CHECK-NEXT: [[SELECTOK:%.*]] = select i1 %a, i1 %p.success, i1 [[OK]]
; CHECK-NEXT: [[FROZENOLD:%.*]] = freeze ptr addrspace(1) [[SELECTOLD]]
; CHECK-NEXT: [[FROZENOK]] = freeze i1 [[SELECTOK]]
; CHECK-NEXT: [[NEXTOLD]] = select i1 %b, ptr addrspace(1) [[OLD]], ptr addrspace(1) [[FROZENOLD]]
; CHECK-NEXT: [[NEXTOK]] = select i1 %b, i1 [[OK]], i1 [[FROZENOK]]
; CHECK-NEXT: %next = add i32 %i, 1
; CHECK-NEXT: %more = icmp ult i32 %next, 2
; CHECK-NEXT: br i1 %more, label %loop, label %exit
; CHECK: %result = xor i1 %saved, %p.success
; CHECK-NEXT: ret i1 %result
entry:
  %cx = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %new monotonic monotonic, align 8
  br label %loop
loop:
  %p = phi {ptr addrspace(1), i1} [{ptr addrspace(1) null, i1 poison}, %entry], [%s, %loop]
  %i = phi i32 [0, %entry], [%next, %loop]
  %saved = phi i1 [false, %entry], [%flag, %loop]
  %oldflag = extractvalue {ptr addrspace(1), i1} %p, 1
  %q = select i1 %a, {ptr addrspace(1), i1} %p, {ptr addrspace(1), i1} %cx
  %fr = freeze {ptr addrspace(1), i1} %q
  %s = select i1 %b, {ptr addrspace(1), i1} %cx, {ptr addrspace(1), i1} %fr
  %flag = extractvalue {ptr addrspace(1), i1} %fr, 1
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 2
  br i1 %more, label %loop, label %exit
exit:
  %result = xor i1 %saved, %oldflag
  ret i1 %result
}

; Both aggregate PHIs must exist before expanding their common freeze.
; Include two entry edges, two latches, a self edge and both insert indices.
define i1 @multiple_phis(ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %new, i1 %a, i1 %b, i1 %done) gc "hotspotgc" {
; CHECK-LABEL: define i1 @multiple_phis(
; CHECK: [[CX:%.*]] = cmpxchg weak volatile ptr addrspace(1) %slot, i32 {{.*}} syncscope("singlethread") acq_rel acquire, align 4, !annotation [[MD:![0-9]+]]
; CHECK-NEXT: [[BITS:%.*]] = extractvalue { i32, i1 } [[CX]], 0
; CHECK-NEXT: [[OLD:%.*]] = inttoptr i32 [[BITS]] to ptr addrspace(3)
; CHECK-NEXT: [[OK:%.*]] = extractvalue { i32, i1 } [[CX]], 1
; CHECK: loop:
; CHECK-NEXT: %p.old = phi ptr addrspace(3) [ [[OLD]], %left ], [ poison, %right ], [ %expected, %latch1 ], [ %p.old, %latch2 ]
; CHECK-NEXT: %p.success = phi i1 [ [[OK]], %left ], [ poison, %right ], [ [[FROZENOK:%.*]], %latch1 ], [ %p.success, %latch2 ]
; CHECK-NEXT: %r.old = phi ptr addrspace(3) [ null, %left ], [ [[OLD]], %right ], [ [[FROZENOLD:%.*]], %latch1 ], [ %expected, %latch2 ]
; CHECK-NEXT: %r.success = phi i1 [ false, %left ], [ [[OK]], %right ], [ [[FROZENOK]], %latch1 ], [ [[FROZENOK]], %latch2 ]
; CHECK-NEXT: [[SELECTOLD:%.*]] = select i1 %a, ptr addrspace(3) %p.old, ptr addrspace(3) %r.old
; CHECK-NEXT: [[SELECTOK:%.*]] = select i1 %a, i1 %p.success, i1 %r.success
; CHECK-NEXT: [[FROZENOLD]] = freeze ptr addrspace(3) [[SELECTOLD]]
; CHECK-NEXT: [[FROZENOK]] = freeze i1 [[SELECTOK]]
; CHECK-NEXT: br i1 %done, label %exit, label %dispatch
; CHECK: exit:
; CHECK-NEXT: %result = xor i1 [[FROZENOK]], %r.success
; CHECK-NEXT: ret i1 %result
entry:
  %cx = cmpxchg weak volatile ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %new syncscope("singlethread") acq_rel acquire, align 4, !annotation !0
  %initial = insertvalue {ptr addrspace(3), i1} {ptr addrspace(3) null, i1 poison}, i1 false, 1
  br i1 %a, label %left, label %right
left:
  br label %loop
right:
  br label %loop
loop:
  %p = phi {ptr addrspace(3), i1} [%cx, %left], [poison, %right], [%changed, %latch1], [%p, %latch2]
  %r = phi {ptr addrspace(3), i1} [%initial, %left], [%cx, %right], [%fr, %latch1], [%changed, %latch2]
  %q = select i1 %a, {ptr addrspace(3), i1} %p, {ptr addrspace(3), i1} %r
  %fr = freeze {ptr addrspace(3), i1} %q
  %changed = insertvalue {ptr addrspace(3), i1} %fr, ptr addrspace(3) %expected, 0
  br i1 %done, label %exit, label %dispatch
dispatch:
  br i1 %b, label %latch1, label %latch2
latch1:
  br label %loop
latch2:
  br label %loop
exit:
  %flag = extractvalue {ptr addrspace(3), i1} %fr, 1
  %oldflag = extractvalue {ptr addrspace(3), i1} %r, 1
  %result = xor i1 %flag, %oldflag
  ret i1 %result
}

!0 = !{!"atomic witness"}
