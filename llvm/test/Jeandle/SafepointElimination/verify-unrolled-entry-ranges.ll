; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %s
; RUN: sed 's/icmp ult i64 %distance, 2/icmp ult i64 %distance, 1/' %s > %t
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t 2>&1 | FileCheck %s --check-prefix=SMALL
; RUN: sed 's/%zero = icmp eq i64 %low, 7/%zero = icmp eq i64 %low, 6/' %s > %t
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t 2>&1 | FileCheck %s --check-prefix=ZERO
; SMALL: loop with header 'main' in function 'clamped'
; ZERO: loop with header 'prologue' in function 'inclusive_remainder'

declare i64 @llvm.umin.i64(i64, i64)
declare i32 @llvm.umax.i32(i32, i32)

; The main-entry test observes the distance before truncation and clamping;
; its range on this edge must be transferred through the actual clamp.
define void @clamped(i32 noundef %base, i32 noundef %end_iv, ptr %sink) "java-method" {
entry:
  %start64 = zext i32 %base to i64
  %end64 = zext i32 %end_iv to i64
  %distance = sub nsw i64 %end64, %start64
  %cap = call i64 @llvm.umin.i64(i64 %distance, i64 1000)
  %small = trunc i64 %cap to i32
  %chunk = call i32 @llvm.umax.i32(i32 %small, i32 1)
  %end = add i32 %base, %chunk
  %rem = and i32 %chunk, 1
  %even = icmp eq i32 %rem, 0
  br i1 %even, label %preheader, label %peel
peel:
  store volatile i32 %base, ptr %sink
  %adjusted = add i32 %base, 1
  br label %preheader
preheader:
  %first = phi i32 [ %base, %entry ], [ %adjusted, %peel ]
  %skip = icmp ult i64 %distance, 2
  br i1 %skip, label %exit, label %main
main:
  %iv = phi i32 [ %first, %preheader ], [ %next, %main ]
  store volatile i32 %iv, ptr %sink
  %next = add i32 %iv, 2
  %done = icmp eq i32 %next, %end
  br i1 %done, label %exit, label %main
exit: ret void
}

; The short prologue is entered exactly when its post-increment counter
; can reach a nonzero remainder. The equivalent guard tests low bits before
; adding one to the inclusive batch distance.
define void @inclusive_remainder(i64 noundef %chunk, ptr %sink) "java-method" {
entry:
  %n = add i64 %chunk, 1
  %rem = and i64 %n, 7
  %low = and i64 %chunk, 7
  %zero = icmp eq i64 %low, 7
  br i1 %zero, label %exit, label %prologue
prologue:
  %iv = phi i64 [ 0, %entry ], [ %next, %prologue ]
  store volatile i64 %iv, ptr %sink
  %next = add i64 %iv, 1
  %done = icmp eq i64 %next, %rem
  br i1 %done, label %exit, label %prologue
exit: ret void
}
!java-method-compilation = !{}
