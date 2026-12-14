; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/%adjusted, 1/%adjusted, 0/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/%begin, 0/%begin, 1/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/i32 %chunk, 1016/i32 %chunk, 1017/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'body' in function 'down' has an uncovered backedge

declare hotspotcc void @jeandle.safepoint_poll()
declare i32 @llvm.umin.i32(i32, i32)

define void @down(i32 noundef %n) "java-method" {
entry:
  %begin = and i32 %n, 65535
  %empty = icmp eq i32 %begin, 0
  br i1 %empty, label %exit, label %outer
outer:
  %base = phi i32 [%begin, %entry], [%remaining, %latch]
  %chunk = call i32 @llvm.umin.i32(i32 %base, i32 1000)
  %last = add nsw i32 %chunk, -1
  %short = icmp ult i32 %last, 7
  br i1 %short, label %latch, label %ph
ph:
  %limit = and i32 %chunk, 1016
  br label %body
body:
  %i = phi i32 [0, %ph], [%next, %body]
  %next = add i32 %i, 8
  %done = icmp eq i32 %next, %limit
  br i1 %done, label %latch, label %body
latch:
  %plus = add i32 %base, 1
  %adjusted = sub i32 %plus, %chunk
  %remaining = sub i32 %base, %chunk
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %remaining)]
  %again = icmp sgt i32 %adjusted, 1
  br i1 %again, label %outer, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
