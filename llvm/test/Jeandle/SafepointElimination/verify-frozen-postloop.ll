; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/icmp ult i32 %first/icmp uge i32 %first/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/phi i32 \[0, %%pre\]/phi i32 [poison, %%pre]/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'loop' in function 'merge' has an uncovered backedge

; A pre-loop can bypass the main loop. Its frozen exit must be defined
; and strictly below UINT_MAX before incrementing the post-loop batch IV.
declare hotspotcc void @safepoint_handler(ptr)
declare i32 @llvm.umin.i32(i32, i32)
declare i32 @llvm.umax.i32(i32, i32)
declare i32 @llvm.uadd.sat.i32(i32, i32)
define void @merge(i32 noundef %n, i32 noundef %first, i32 noundef %end, i1 %flag, ptr addrspace(2) %word) "java-method" {
entry:
  %valid = icmp ne i32 %n, 0
  br i1 %valid, label %pre, label %exit
pre:
  %target = call i32 @llvm.umin.i32(i32 %n, i32 %end)
  br i1 %flag, label %bypass, label %test
test:
  %ok = icmp ult i32 %first, %n
  br i1 %ok, label %bypass, label %exit
bypass:
  %after = phi i32 [0, %pre], [%first, %test]
  %frozen = freeze i32 %after
  %more = icmp ult i32 %frozen, %target
  br i1 %more, label %mainexit, label %ph
mainexit:
  %remain = icmp ult i32 %end, %n
  br i1 %remain, label %ph, label %exit
ph:
  %initial = phi i32 [%target, %mainexit], [%frozen, %bypass]
  br label %outer
outer:
  %base = phi i32 [%initial, %ph], [%stop, %backedge]
  %cap = call i32 @llvm.uadd.sat.i32(i32 %base, i32 1000)
  %clamp = call i32 @llvm.umin.i32(i32 %cap, i32 %n)
  %nextbase = add i32 %base, 1
  %stop = call i32 @llvm.umax.i32(i32 %clamp, i32 %nextbase)
  br label %loop
loop:
  %i = phi i32 [%base, %outer], [%next, %loop]
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %stop
  br i1 %done, label %continue, label %loop
continue:
  %again = icmp ult i32 %stop, %n
  br i1 %again, label %poll, label %exit
poll:
  %value = load volatile i64, ptr addrspace(2) %word, !jeandle.poll.word !0
  %bits = and i64 %value, 1
  %none = icmp eq i64 %bits, 0
  br i1 %none, label %backedge, label %slow
slow:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"()]
  br label %backedge
backedge:
  br label %outer
exit:
  ret void
}
!java-method-compilation = !{}
!0 = !{i64 1}
