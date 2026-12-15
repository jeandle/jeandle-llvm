; RUN: opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -S %s | FileCheck %s
; RUN: opt -passes=safepoint-strip-mining -jeandle-loop-strip-mining-iter=999 -S %s | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/\[ 0, %entry \]/[ %init, %entry ]/' %s | opt -passes=safepoint-strip-mining -jeandle-loop-strip-mining-iter=1000 -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/\[ 0, %entry \]/[ -3, %entry ]/' %s | opt -passes=safepoint-strip-mining -jeandle-loop-strip-mining-iter=1000 -S | FileCheck %s --check-prefix=ODD
; RUN: opt -passes='function(safepoint-strip-mining),default<O3>' -unroll-count=4 -unroll-runtime -verify-each -S %s | FileCheck %s --check-prefix=UNROLL

declare hotspotcc void @jeandle.safepoint_poll()

; Only the low three bits of the full batch distance are zero. Preserve
; the real induction for the wider mask, the data and the JVM frame.
define i32 @periodic(i32 noundef %n, i32 noundef %init, i32 %seed) "java-method" {
; CHECK-LABEL: @periodic(
; CHECK: loop:
; CHECK: %inner.tick = phi i32 [ 0,
; CHECK: %low = and i32 %inner.tick, 1
; CHECK: %high = and i32 %i, 15
; CHECK: %next = add {{.*}}i32 %i, 1
; CHECK: call hotspotcc void @jeandle.safepoint_poll() {{.*}}"deopt"(i32 %outer.iv.next,
; ODD-LABEL: @periodic(
; ODD: %inner.tick = phi i32 [ -3,
; ODD: %low = and i32 %inner.tick, 1
; KEEP-LABEL: @periodic(
; KEEP-DAG: %outer.iv = phi
; KEEP-DAG: %low = and i32 %i, 1
; UNROLL-LABEL: @periodic(
; UNROLL: loop:
; UNROLL-NOT: select i1
; UNROLL: xor i32
; UNROLL-NOT: select i1
; UNROLL: xor i32
; UNROLL-NOT: select i1
; UNROLL: br i1
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %acc = phi i32 [ %seed, %entry ], [ %v, %loop ]
  %low = and i32 %i, 1
  %high = and i32 %i, 15
  %odd = icmp ne i32 %low, 0
  %a = add i32 %acc, %high
  %b = xor i32 %acc, %i
  %v = select i1 %odd, i32 %a, i32 %b
  %next = add nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i32 %v) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  %result = phi i32 [ %v, %loop ]
  ret i32 %result
}

!java-method-compilation = !{}
