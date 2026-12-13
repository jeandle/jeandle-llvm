; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed '/^  call hotspotcc void @jeandle.safepoint_poll/d' %s > %t
; RUN: not --crash opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %t 2>&1 | FileCheck %s --check-prefix=OUTER
; RUN: sed 's/ = zext i32 %base to i64/ = zext i32 %other to i64/' %s > %t
; RUN: not --crash opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %t 2>&1 | FileCheck %s --check-prefix=INNER
; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output %t 2>&1 | FileCheck %s --check-prefix=SCALAR
; OUTER: loop with header 'outer' in function 'unrolled' has an uncovered backedge
; RUN: sed 's/i32 \[ 0, %entry \]/i32 [ undef, %entry ]/' %s > %t
; RUN: not --crash opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %t 2>&1 | FileCheck %s --check-prefix=INNER
; INNER: loop with header 'main' in function 'unrolled' has an uncovered backedge
; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output %t 2>&1 | FileCheck %s --check-prefix=SCALAR
; SCALAR: loop with header 'main' in function 'scalar' has an uncovered backedge

; The unrolled body advances from base or a later value reached by
; its prologue. Only the inner loops are bounded by the saturated sum.
declare hotspotcc void @jeandle.safepoint_poll()
declare i32 @llvm.uadd.sat.i32(i32, i32)
declare i32 @llvm.umin.i32(i32, i32)

define void @unrolled(i32 noundef %end, i32 noundef %other, i64 noundef %n) "java-method" {
entry:
  br label %outer
outer:
  %base = phi i32 [ 0, %entry ], [ %resume, %poll ]
  %cap = call i32 @llvm.uadd.sat.i32(i32 %base, i32 1000)
  %limit = call i32 @llvm.umin.i32(i32 %cap, i32 %end)
  %wide = zext i32 %limit to i64
  %start = zext i32 %base to i64
  %rem = and i64 %n, 3
  %skip = icmp eq i64 %rem, 0
  br i1 %skip, label %preheader, label %prologue
prologue:
  %pi = phi i64 [ %start, %outer ], [ %pnext, %prologue ]
  %i = phi i64 [ 0, %outer ], [ %next, %prologue ]
  %pnext = add nuw i64 %pi, 1
  %next = add nuw i64 %i, 1
  %done = icmp eq i64 %next, %rem
  br i1 %done, label %preheader, label %prologue
preheader:
  %first = phi i64 [ %start, %outer ], [ %pnext, %prologue ]
  br label %main
main:
  %iv = phi i64 [ %first, %preheader ], [ %step, %main ]
  %step = add nuw i64 %iv, 4
  %more = icmp ult i64 %step, %wide
  br i1 %more, label %main, label %poll
poll:
  %resume = trunc i64 %step to i32
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %resume)]
  br label %outer
}
!java-method-compilation = !{}

; A scalar remainder loop can start directly at the widened base without
; a prologue or merge. The changed-base and undef variants must still fail.
define void @scalar(i32 noundef %end, i32 noundef %other, ptr %out) "java-method" {
entry:
  br label %outer
outer:
  %base = phi i32 [ 0, %entry ], [ %resume, %poll ]
  %cap = call i32 @llvm.uadd.sat.i32(i32 %base, i32 1000)
  %limit = call i32 @llvm.umin.i32(i32 %cap, i32 %end)
  %wide = zext i32 %limit to i64
  %start = zext i32 %base to i64
  br label %main
main:
  %iv = phi i64 [ %start, %outer ], [ %step, %main ]
  store volatile i64 %iv, ptr %out
  %step = add nuw i64 %iv, 1
  %more = icmp ult i64 %step, %wide
  br i1 %more, label %main, label %poll
poll:
  %resume = trunc i64 %step to i32
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %resume)]
  br label %outer
}
