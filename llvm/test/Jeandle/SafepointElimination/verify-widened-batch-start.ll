; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/trunc nuw i64 %next/trunc i64 %next/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD0
; BAD0: loop with header 'main' in function 'peeled' has an uncovered backedge
; RUN: sed 's/i32 %n, i32 1000/i32 %n, i32 1001/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD1
; BAD1: loop with header 'main' in function 'peeled' has an uncovered backedge
; RUN: sed 's/zext nneg/zext/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD2
; BAD2: loop with header 'main' in function 'fixed_prefix' has an uncovered backedge
; RUN: sed 's/add nuw nsw i64 %wide, 2/add nsw i64 %wide, -2/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD3
; BAD3: loop with header 'main' in function 'fixed_prefix' has an uncovered backedge
; RUN: sed 's/add nuw i32 %base/add i32 %base/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD4
; BAD4: loop with header 'main' in function 'unsigned_clamp' has an uncovered backedge
; RUN: sed 's/%neg, -8/%neg, -7/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=BAD5
; BAD5: loop with header 'main' in function 'unsigned_clamp' has an uncovered backedge

; RUN: sed 's/call void @llvm.assume/call void @ordinary/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s --check-prefix=CALL
; CALL: loop with header 'main' in function 'peeled' has an uncovered backedge

declare void @llvm.assume(i1)
declare void @ordinary(i1)
declare i32 @llvm.umin.i32(i32, i32)

; The main loop starts at the widened base or at a later prologue IV.
; Range checks on the fast path have become assumptions.
define void @peeled(i32 noundef %base, i32 noundef %n, ptr %out) "java-method" {
entry:
  %wide = zext nneg i32 %base to i64
  %chunk = call i32 @llvm.umin.i32(i32 %n, i32 1000)
  %limit = add nuw nsw i32 %base, %chunk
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
  %valid = icmp ne i64 %iv, -1
  call void @llvm.assume(i1 %valid)
  store volatile i64 %iv, ptr %out
  %next = add nuw nsw i64 %iv, 8
  %idx = trunc nuw i64 %next to i32
  %more = icmp sgt i32 %limit, %idx
  br i1 %more, label %main, label %exit
exit:
  ret void
}

define void @fixed_prefix(i32 noundef %base, i32 noundef %n, ptr %out) "java-method" {
entry:
  %wide = zext nneg i32 %base to i64
  %chunk = call i32 @llvm.umin.i32(i32 %n, i32 8)
  %limit = add nuw nsw i32 %base, %chunk
  %start = add nuw nsw i64 %wide, 2
  br label %main
main:
  %iv = phi i64 [%start, %entry], [%next, %main]
  store volatile i64 %iv, ptr %out
  %next = add nuw nsw i64 %iv, 1
  %idx = trunc nuw i64 %next to i32
  %more = icmp sgt i32 %limit, %idx
  br i1 %more, label %main, label %exit
exit:
  ret void
}

declare i32 @llvm.uadd.sat.i32(i32, i32)
declare i32 @llvm.umax.i32(i32, i32)

define void @unsigned_clamp(i32 noundef %base, i32 noundef %n, ptr %out) "java-method" {
entry:
  %sat = call i32 @llvm.uadd.sat.i32(i32 %base, i32 1000)
  %cap = call i32 @llvm.umin.i32(i32 %sat, i32 %n)
  %first = add nuw i32 %base, 1
  %stop = call i32 @llvm.umax.i32(i32 %cap, i32 %first)
  %wide = zext i32 %base to i64
  %limit = zext i32 %stop to i64
  %count = sub nsw i64 %limit, %wide
  %rem = and i64 %count, 7
  %skip = icmp eq i64 %rem, 0
  br i1 %skip, label %join, label %prologue
prologue:
  %iv.peel = phi i64 [%wide, %entry], [%advanced, %prologue]
  %k = phi i64 [0, %entry], [%inc, %prologue]
  %advanced = add nuw nsw i64 %iv.peel, 1
  %inc = add i64 %k, 1
  %done = icmp eq i64 %inc, %rem
  br i1 %done, label %join, label %prologue
join:
  %start = phi i64 [%wide, %entry], [%advanced, %prologue]
  %neg = sub nsw i64 %wide, %limit
  %short = icmp ugt i64 %neg, -8
  br i1 %short, label %exit, label %main
main:
  %iv = phi i64 [%start, %join], [%next, %main]
  store volatile i64 %iv, ptr %out
  %next = add nuw nsw i64 %iv, 8
  %last = icmp eq i64 %next, %limit
  br i1 %last, label %exit, label %main
exit:
  ret void
}

!java-method-compilation = !{}
