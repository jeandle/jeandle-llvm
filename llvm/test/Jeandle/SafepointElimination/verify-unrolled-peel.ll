; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/%large = icmp ne i32 %base, 31/%large = icmp ne i32 %base, 30/' %s > %t
; RUN: not --crash opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %t 2>&1 | FileCheck %s
; RUN: sed 's/%adjusted = add i32 %base, 1/%adjusted = add i32 %base, 2/' %s > %t
; RUN: not --crash opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %t 2>&1 | FileCheck %s
; CHECK: loop with header 'main' in function 'peeled' has an uncovered backedge path

; O3 peels a single iteration for an odd batch, then compares the original
; source IV against 31 instead of comparing the clamped count against two.
declare i64 @llvm.umin.i64(i64, i64)
define void @peeled(i32 noundef %base, ptr %out) "java-method" {
entry:
  %nonempty = icmp slt i32 %base, 32
  br i1 %nonempty, label %dispatch, label %exit
dispatch:
  %start = sext i32 %base to i64
  %distance = sub nsw i64 32, %start
  %capped = call i64 @llvm.umin.i64(i64 %distance, i64 1000)
  %chunk = trunc nuw nsw i64 %capped to i32
  %end = add nsw i32 %base, %chunk
  %rem = and i32 %chunk, 1
  %even = icmp eq i32 %rem, 0
  br i1 %even, label %preheader, label %peel
peel:
  store volatile i32 %base, ptr %out
  %adjusted = add i32 %base, 1
  br label %preheader
preheader:
  %first = phi i32 [ %base, %dispatch ], [ %adjusted, %peel ]
  %large = icmp ne i32 %base, 31
  br i1 %large, label %main, label %exit
main:
  %iv = phi i32 [ %first, %preheader ], [ %next, %main ]
  store volatile i32 %iv, ptr %out
  %next = add nsw i32 %iv, 2
  %done = icmp eq i32 %next, %end
  br i1 %done, label %exit, label %main
exit:
  ret void
}
