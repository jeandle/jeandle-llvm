; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=32 -jeandle-verify-safepoint-coverage=warn -disable-output %s 2>&1 | FileCheck %s --implicit-check-not=SafepointCoverageVerifier
; RUN: sed 's/range(i32 0, 2147483647) %base, i32 noundef %len/%base, i32 noundef %len/' %s > %t
; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=32 -jeandle-verify-safepoint-coverage=warn -disable-output %t 2>&1 | FileCheck %s --check-prefix=INVALID
; RUN: sed 's/%last, 1/%last, 0/' %s > %t
; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=32 -jeandle-verify-safepoint-coverage=warn -disable-output %t 2>&1 | FileCheck %s --check-prefix=INVALID
; RUN: sed 's/%iv, 2/%iv, 4/' %s > %t
; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=32 -jeandle-verify-safepoint-coverage=warn -disable-output %t 2>&1 | FileCheck %s --check-prefix=INVALID
; INVALID: loop with header 'main' in function 'post_tested'
; CHECK: SafepointCoverageVerifier: loop with header 'loop' in function 'wrap'
; CHECK: SafepointCoverageVerifier: loop with header 'loop' in function 'oversized'
; CHECK: SafepointCoverageVerifier: loop with header 'main' in function 'unstable'

; O3 widens the array index for a GEP, but keeps the strip-mined
; comparison in the Java int domain.
define void @widened(i32 noundef range(i32 0, 2147483647) %base, i32 noundef %n, ptr %out) "java-method" {
entry:
  %chunk = call i32 @llvm.umin.i32(i32 %n, i32 32)
  %limit = add nuw nsw i32 %base, %chunk
  %wide = zext nneg i32 %base to i64
  br label %loop
loop:
  %iv = phi i64 [ %wide, %entry ], [ %next, %loop ]
  store volatile i64 %iv, ptr %out
  %next = add nuw nsw i64 %iv, 1
  %idx = trunc nuw i64 %next to i32
  %more = icmp slt i32 %idx, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; At INT_MAX and zero chunk the first update can wrap in the comparison.
define void @wrap(i32 noundef %base, i32 noundef %n, ptr %out) "java-method" {
entry:
  %chunk = call i32 @llvm.umin.i32(i32 %n, i32 32)
  %limit = add nuw nsw i32 %base, %chunk
  %wide = zext nneg i32 %base to i64
  br label %loop
loop:
  %iv = phi i64 [ %wide, %entry ], [ %next, %loop ]
  store volatile i64 %iv, ptr %out
  %next = add nuw nsw i64 %iv, 1
  %idx = trunc nuw i64 %next to i32
  %more = icmp slt i32 %idx, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

define void @oversized(i32 noundef range(i32 0, 2147483647) %base, i32 noundef %n, ptr %out) "java-method" {
entry:
  %chunk = call i32 @llvm.umin.i32(i32 %n, i32 33)
  %limit = add nuw nsw i32 %base, %chunk
  %wide = zext nneg i32 %base to i64
  br label %loop
loop:
  %iv = phi i64 [ %wide, %entry ], [ %next, %loop ]
  store volatile i64 %iv, ptr %out
  %next = add nuw nsw i64 %iv, 1
  %idx = trunc nuw i64 %next to i32
  %more = icmp slt i32 %idx, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; The post-tested count is max(base + chunk, base + 1) - base.
; Losing the bound on base allows a zero count at INT_MAX. A weakened
; entry guard or a stride inconsistent with the peel also breaks coverage.
define void @post_tested(i32 noundef range(i32 0, 2147483647) %base, i32 noundef %len, ptr %out) "java-method" {
entry:
  %chunk = call i32 @llvm.umin.i32(i32 %len, i32 32)
  %end = add i32 %base, %chunk
  %one = add i32 %base, 1
  %limit = call i32 @llvm.smax.i32(i32 %end, i32 %one)
  %count = sub i32 %limit, %base
  %rem = and i32 %count, 1
  %even = icmp eq i32 %rem, 0
  br i1 %even, label %preheader, label %peel
peel:
  store volatile i32 %base, ptr %out
  br label %preheader
preheader:
  %first = phi i32 [ %base, %entry ], [ %one, %peel ]
  %last = add i32 %count, -1
  %skip = icmp ult i32 %last, 1
  br i1 %skip, label %exit, label %main
main:
  %iv = phi i32 [ %first, %preheader ], [ %next, %main ]
  store volatile i32 %iv, ptr %out
  %next = add i32 %iv, 2
  %done = icmp eq i32 %next, %limit
  br i1 %done, label %exit, label %main
exit: ret void
}

; Count and base have independent sources. If the base can vary between
; uses, the peeled start and the target can have different parity.
define void @unstable(i1 noundef %cond, i32 noundef range(i32 0, 2048) %offset, ptr %sink) "java-method" {
start:
  br i1 %cond, label %entry, label %other
other:
  br label %entry
entry:
  %base = phi i32 [ undef, %start ], [ 10, %other ]
  %n = sub i32 2048, %offset
  %chunk = call i32 @llvm.umin.i32(i32 %n, i32 32)
  %end = add i32 %base, %chunk
  %rem = and i32 %chunk, 1
  %even = icmp eq i32 %rem, 0
  br i1 %even, label %preheader, label %peel
peel:
  store volatile i32 %offset, ptr %sink
  %adjusted = add i32 %base, 1
  br label %preheader
preheader:
  %first = phi i32 [ %base, %entry ], [ %adjusted, %peel ]
  %m1 = add i32 %chunk, -1
  %large = icmp uge i32 %m1, 1
  br i1 %large, label %main, label %exit
main:
  %iv = phi i32 [ %first, %preheader ], [ %next, %main ]
  store volatile i32 %offset, ptr %sink
  %next = add i32 %iv, 2
  %done = icmp eq i32 %next, %end
  br i1 %done, label %exit, label %main
exit: ret void
}

declare i32 @llvm.smax.i32(i32, i32)
declare i32 @llvm.umin.i32(i32, i32)
!java-method-compilation = !{}
