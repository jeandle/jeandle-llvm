; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/i64 1000)/i64 1001)/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/\[0, %entry\]/[-1, %entry]/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp slt i32 %end32/icmp sle i32 %end32/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'main' in function 'widened' has an uncovered backedge

declare hotspotcc void @jeandle.safepoint_poll()
declare i64 @llvm.smin.i64(i64, i64)
declare i32 @llvm.smax.i32(i32, i32)

; The entry guard keeps the outer PHI nonnegative and below INT_MAX.
; Widening the start and end then preserves their positive distance.
define void @widened(i32 noundef %limit) "java-method" {
entry:
  %wide = sext i32 %limit to i64
  br label %outer
outer:
  %base32 = phi i32 [0, %entry], [%end32, %poll]
  %signed = sext i32 %base32 to i64
  %dist = sub nsw i64 %wide, %signed
  %cap = call i64 @llvm.smin.i64(i64 %dist, i64 1000)
  %chunk = trunc i64 %cap to i32
  %clamp = add i32 %base32, %chunk
  %one = add i32 %base32, 1
  %end32 = call i32 @llvm.smax.i32(i32 %clamp, i32 %one)
  %base = zext i32 %base32 to i64
  %end = zext i32 %end32 to i64
  %count = sub i64 %end, %base
  %rem = and i64 %count, 7
  %skip = icmp eq i64 %rem, 0
  br i1 %skip, label %join, label %prologue
prologue:
  %iv = phi i64 [%base, %outer], [%next, %prologue]
  %k = phi i64 [0, %outer], [%kn, %prologue]
  %next = add i64 %iv, 1
  %kn = add i64 %k, 1
  %done = icmp eq i64 %kn, %rem
  br i1 %done, label %join, label %prologue
join:
  %start = phi i64 [%base, %outer], [%next, %prologue]
  %reverse = sub i64 %base, %end
  %short = icmp ugt i64 %reverse, -8
  br i1 %short, label %poll, label %main
main:
  %i = phi i64 [%start, %join], [%in, %main]
  %in = add nuw i64 %i, 8
  %last = icmp eq i64 %in, %end
  br i1 %last, label %poll, label %main
poll:
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i64 %end)]
  %more = icmp slt i32 %end32, %limit
  br i1 %more, label %outer, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
