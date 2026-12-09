; RUN: opt -passes='loop(indvars),safepoint-poll-elimination<early>,verify<jeandle-safepoint-coverage>' \
; RUN:   -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -S %s | FileCheck %s --check-prefixes=CHECK,COUNTED
; RUN: opt -passes='loop(indvars),safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' \
; RUN:   -jeandle-loop-strip-mining-iter=4294967295 -jeandle-verify-safepoint-coverage=fatal -S %s | FileCheck %s --check-prefixes=CHECK,BUDGET

; Indvars caches the bound inferred from the unsigned range check, then
; replaces the check with equality against a clamped limit. The rewritten
; latch still compares the IV against the ordered int limit. The positive
; budget requires a numerical bound on the current IR.
; CHECK-LABEL: define void @bounded_access(
; CHECK: call i32 @llvm.umax.i32
; COUNTED-NOT: call hotspotcc void @jeandle.safepoint_poll()
; BUDGET: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: ret void

target datalayout = "n32:64"
declare hotspotcc void @jeandle.safepoint_poll()

define void @bounded_access(i32 noundef %start, i32 noundef %count, i32 noundef range(i32 0, -2147483648) %length) "java-method" {
entry:
  %end = add i32 %start, %count
  %entered = icmp slt i32 %start, %end
  br i1 %entered, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %iv = phi i32 [ %start, %preheader ], [ %next, %latch ]
  %inbounds = icmp ult i32 %iv, %length
  br i1 %inbounds, label %latch, label %exit
latch:
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp eq i32 %next, %end
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

!java-method-compilation = !{}
