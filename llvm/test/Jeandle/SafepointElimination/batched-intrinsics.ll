; RUN: opt -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -S %s | FileCheck %s
; RUN: opt -passes='loop-simplify,lcssa,safepoint-strip-mining,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=32 -jeandle-verify-safepoint-coverage=fatal -verify-each -S %s | FileCheck %s

; RUN: opt -passes='safepoint-poll-normalization,simplifycfg,safepoint-poll-elimination' -jeandle-loop-strip-mining-iter=0 -verify-each -S %s | FileCheck %s --check-prefix=CLONE

; Both the first comparison batch and a search that misses within the
; first batch can consume the full budget without servicing a request.
declare hotspotcc void @jeandle.safepoint_poll()
declare hotspotcc i32 @jeandle.string_equals(ptr addrspace(1), ptr addrspace(1), i32) "gc-leaf-function"
declare hotspotcc i32 @jeandle.string_indexof_char(ptr addrspace(1), i32, i32, i32, i1) "jeandle.not-guaranteed-safepoint"

; CHECK-LABEL: define void @short_parent(
; CHECK: loop:
; CHECK: call hotspotcc i32 @jeandle.string_equals(
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: sibling:
; CHECK-NOT: @jeandle.safepoint_poll
; CHECK: ret void
define void @short_parent(ptr addrspace(1) %s, ptr addrspace(1) %t, ptr %p) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %v = call hotspotcc i32 @jeandle.string_equals(ptr addrspace(1) %s, ptr addrspace(1) %t, i32 1024)
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i, i32 %v) ]
  %next = add nsw i32 %i, 1
  %more = icmp slt i32 %next, 32
  br i1 %more, label %loop, label %between
between:
  br label %sibling
sibling:
  %j = phi i32 [ 0, %between ], [ %inc, %sibling ]
  store volatile i32 %j, ptr %p
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %j) ]
  %inc = add nsw i32 %j, 1
  %again = icmp slt i32 %inc, 32
  br i1 %again, label %sibling, label %exit
exit:
  ret void
}

; CHECK-LABEL: define void @dynamic_parent(
; CHECK: loop:
; CHECK: call hotspotcc i32 @jeandle.string_indexof_char(
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll()
; CHECK-NOT: .batch.poll
; CHECK: ret void
define void @dynamic_parent(ptr addrspace(1) %s, i32 noundef %n) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %v = call hotspotcc i32 @jeandle.string_indexof_char(ptr addrspace(1) %s, i32 %i, i32 0, i32 1024, i1 false) [ "deopt"(i32 %i) ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i, i32 %v) ]
  %next = add nsw i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; A version in which the intrinsic disappears during simplification
; still carries the source loop's polling policy.
; CLONE-LABEL: define void @specialized(
; CLONE-NOT: call hotspotcc i32 @jeandle.string_equals
; CLONE: call hotspotcc void @jeandle.safepoint_poll()
; CLONE: !{!"jeandle.batched.intrinsic.loop", i32 1}
define void @specialized(ptr addrspace(1) %s, ptr addrspace(1) %t, ptr %p) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  br i1 false, label %compare, label %latch
compare:
  %v = call hotspotcc i32 @jeandle.string_equals(ptr addrspace(1) %s, ptr addrspace(1) %t, i32 1024)
  store i32 %v, ptr %p
  br label %latch
latch:
  store volatile i32 %i, ptr %p
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i) ]
  %next = add nsw i32 %i, 1
  %more = icmp slt i32 %next, 32
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

!java-method-compilation = !{}
