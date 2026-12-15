; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %s
; RUN: sed 's/i32 8000)/i32 8008)/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/trunc nuw nsw/trunc nuw/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/add nuw nsw i64 %iv.peel, 1/add nsw i64 %iv.peel, -1/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/%base, %chunk/%n, %chunk/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; CHECK: loop with header 'main' in function 'peeled' has an uncovered backedge

declare i32 @llvm.umin.i32(i32, i32)

; The main loop starts at the widened base or at a later prologue IV.
; Its stride and the lossless latch truncation bound the number of backedges.
define void @peeled(i32 noundef %base, i32 noundef %n, ptr %out) "java-method" {
entry:
  %wide = zext nneg i32 %base to i64
  %chunk = call i32 @llvm.umin.i32(i32 %n, i32 8000)
  %limit = add nsw i32 %base, %chunk
  %rem = and i32 %chunk, 7
  %skip = icmp eq i32 %rem, 0
  br i1 %skip, label %join, label %prologue
prologue:
  %iv.peel = phi i64 [%wide, %entry], [%advanced, %prologue]
  %k = phi i32 [0, %entry], [%inc, %prologue]
  %advanced = add nuw nsw i64 %iv.peel, 1
  %inc = add i32 %k, 1
  %done = icmp eq i32 %inc, %rem
  br i1 %done, label %join, label %prologue
join:
  %start = phi i64 [%wide, %entry], [%advanced, %prologue]
  br label %main
main:
  %iv = phi i64 [%start, %join], [%next, %main]
  store volatile i64 %iv, ptr %out
  %next = add nuw nsw i64 %iv, 8
  %idx = trunc nuw nsw i64 %next to i32
  %more = icmp sgt i32 %limit, %idx
  br i1 %more, label %main, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
