; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/i32 1000)/i32 1001)/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/i32 %reverse, -8/i32 %reverse, -7/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/add i32 %iv, 1/add i32 %iv, 2/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'main' in function 'ascending' has an uncovered backedge

declare hotspotcc void @jeandle.safepoint_poll()
declare i32 @llvm.uadd.sat.i32(i32, i32)
declare i32 @llvm.umin.i32(i32, i32)
declare i32 @llvm.umax.i32(i32, i32)

define void @ascending(i32 noundef %limit) "java-method" {
entry:
  br label %outer
outer:
  %base = phi i32 [0, %entry], [%end, %poll]
  %cap = call i32 @llvm.uadd.sat.i32(i32 %base, i32 1000)
  %clamp = call i32 @llvm.umin.i32(i32 %cap, i32 %limit)
  %one = add nuw i32 %base, 1
  %end = call i32 @llvm.umax.i32(i32 %clamp, i32 %one)
  %count = sub i32 %end, %base
  %rem = and i32 %count, 7
  %skip = icmp eq i32 %rem, 0
  br i1 %skip, label %join, label %prologue
prologue:
  %iv = phi i32 [%base, %outer], [%next, %prologue]
  %k = phi i32 [0, %outer], [%kn, %prologue]
  %next = add i32 %iv, 1
  %kn = add i32 %k, 1
  %done = icmp eq i32 %kn, %rem
  br i1 %done, label %join, label %prologue
join:
  %start = phi i32 [%base, %outer], [%next, %prologue]
  %reverse = sub i32 %base, %end
  %short = icmp ugt i32 %reverse, -8
  br i1 %short, label %poll, label %main
main:
  %i = phi i32 [%start, %join], [%in, %main]
  %in = add nuw i32 %i, 8
  %last = icmp eq i32 %in, %end
  br i1 %last, label %poll, label %main
poll:
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %end)]
  %more = icmp ult i32 %end, %limit
  br i1 %more, label %outer, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
