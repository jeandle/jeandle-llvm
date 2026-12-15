; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/i64 %base, i64 2/i64 %base, i64 3/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/add nuw i64 %base/add i64 %base/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/icmp eq i64 %rem, 0/icmp eq i64 %rem, 1/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'prol' in function 'unsigned_remainder' has an uncovered backedge

declare i64 @llvm.uadd.sat.i64(i64, i64)
declare i64 @llvm.umin.i64(i64, i64)
declare i64 @llvm.umax.i64(i64, i64)

; The clamp constrains the distance more tightly than its low-bit mask.
define void @unsigned_remainder(i64 noundef %base, i64 noundef %limit, ptr %out) "java-method" {
entry:
  %cap = call i64 @llvm.uadd.sat.i64(i64 %base, i64 2)
  %clamped = call i64 @llvm.umin.i64(i64 %cap, i64 %limit)
  %first = add nuw i64 %base, 1
  %end = call i64 @llvm.umax.i64(i64 %clamped, i64 %first)
  %distance = sub i64 %end, %base
  %rem = and i64 %distance, 7
  %skip = icmp eq i64 %rem, 0
  br i1 %skip, label %exit, label %prol
prol:
  %k = phi i64 [0, %entry], [%kn, %prol]
  store volatile i64 %k, ptr %out
  %kn = add i64 %k, 1
  %done = icmp eq i64 %kn, %rem
  br i1 %done, label %exit, label %prol
exit:
  ret void
}

!java-method-compilation = !{}
