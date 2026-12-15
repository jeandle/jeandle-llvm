; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %s
; RUN: sed 's/i64 1000)/i64 1001)/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/add i32 %base, %chunk/add i32 %n, %chunk/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/icmp slt i32 %end/icmp sle i32 %end/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/add i32 %iv, 1/add i32 %iv, 2/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/icmp eq i32 %next/icmp eq i32 %iv/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/icmp eq i32 %next, %end/icmp eq i32 %next, %clamp/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/i32 noundef %n/i32 %n/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/() \["deopt"/() "jeandle.strip-mined-poll" ["deopt"/' %s > %t
; RUN: opt -disable-output -passes='verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t
; RUN: sed 's/i64 1000)/i64 1001)/' %t | opt -disable-output -passes='verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/add i32 %iv, 1/add nsw i32 %iv, 1/;s/icmp eq i32 %next, %end/icmp sge i32 %next, %clamp/' %s > %t
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t
; RUN: sed 's/i64 1000)/i64 1001)/' %t | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/\[0, %entry\]/[-2147483648, %entry]/;s/add i32 %base, %chunk/add i32 %base, -1/' %t | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; CHECK: loop with header 'inner' in function 'unit_step' has an uncovered backedge

declare hotspotcc void @jeandle.safepoint_poll()
declare i64 @llvm.umin.i64(i64, i64)
declare i32 @llvm.smax.i32(i32, i32)

; The first chunk can be zero. The signed maximum advances by at least
; one because the outer continuation excludes INT_MAX on the next batch.
define void @unit_step(i32 noundef %n, ptr %out) "java-method" {
entry:
  %wide = zext i32 %n to i64
  br label %outer
outer:
  %base = phi i32 [0, %entry], [%end, %poll]
  %start = zext i32 %base to i64
  %distance = sub nsw i64 %wide, %start
  %cap = call i64 @llvm.umin.i64(i64 %distance, i64 1000)
  %chunk = trunc nuw nsw i64 %cap to i32
  %clamp = add i32 %base, %chunk
  %one = add i32 %base, 1
  %end = call i32 @llvm.smax.i32(i32 %clamp, i32 %one)
  br label %inner
inner:
  %iv = phi i32 [%base, %outer], [%next, %inner]
  store volatile i32 %iv, ptr %out
  %next = add i32 %iv, 1
  %done = icmp eq i32 %next, %end
  br i1 %done, label %poll, label %inner
poll:
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %end)]
  %more = icmp slt i32 %end, %n
  br i1 %more, label %outer, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
