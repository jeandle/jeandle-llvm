; RUN: opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s
; RUN: sed -e 's/store i32/store volatile i32/g' -e 's/store i64/store volatile i64/g' %s | opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,verify<jeandle-safepoint-coverage>' -S | FileCheck %s --check-prefix=VOLATILE
; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,jeandle-long-counted-loop,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s --check-prefix=LONG
; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=13 -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s --check-prefix=REPEATED

declare hotspotcc void @jeandle.safepoint_poll()

; InstCombine tests the pre-increment IV. Both loops execute 1024 times.
; The original IV can drive 1000-iteration batches without a second counter.
define void @stride2(ptr %out) "java-method" {
; REPEATED-LABEL: @stride2(
; REPEATED-NOT: batch.tick
; REPEATED: %done = icmp sge i32 %next, %outer.inner.limit
; VOLATILE-LABEL: @stride2(
; VOLATILE: %done = icmp sge i32 %next, %outer.inner.limit
; CHECK-LABEL: @stride2(
; CHECK-NOT: batch.tick
; CHECK: %next = add nuw nsw i32 %iv, 2
; CHECK-NEXT: %done = icmp eq i32 %next, %outer.inner.limit
; CHECK: %outer.batch.chunk = call i32 @llvm.umin.i32(i32 %outer.batch.dist, i32 2000)
; CHECK: %outer.batch.advance = call i32 @llvm.umax.i32(i32 %outer.batch.chunk, i32 2)
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #{{[0-9]+}} [ "deopt"(i32 %outer.iv.next) ]
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  store i32 %iv, ptr %out
  %next = add nuw nsw i32 %iv, 2
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp samesign ugt i32 %iv, 2045
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define void @stride3(ptr %out) "java-method" {
; REPEATED-LABEL: @stride3(
; REPEATED-NOT: batch.tick
; REPEATED: %done = icmp sge i32 %next, %outer.inner.limit
; VOLATILE-LABEL: @stride3(
; VOLATILE: %done = icmp sge i32 %next, %outer.inner.limit
; CHECK-LABEL: @stride3(
; CHECK-NOT: batch.tick
; CHECK: %next = add nuw nsw i32 %iv, 3
; CHECK-NEXT: %done = icmp eq i32 %next, %outer.inner.limit
; CHECK: %outer.batch.chunk = call i32 @llvm.umin.i32(i32 %outer.batch.dist, i32 3000)
; CHECK: %outer.batch.advance = call i32 @llvm.umax.i32(i32 %outer.batch.chunk, i32 3)
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #{{[0-9]+}} [ "deopt"(i32 %outer.iv.next) ]
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  store i32 %iv, ptr %out
  %next = add nuw nsw i32 %iv, 3
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp samesign ugt i32 %iv, 3068
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; When the distance is not a multiple of the step, equality would miss
; the final exit. Keep a relational test on the updated induction instead.
define void @unaligned(ptr %out) "java-method" {
; CHECK-LABEL: @unaligned(
; CHECK-NOT: batch.tick
; CHECK: %next = add nuw nsw i32 %iv, 3
; CHECK-NEXT: %done = icmp sge i32 %next, %outer.inner.limit
; CHECK: %outer.cond = icmp slt i32 %outer.iv, 3072
entry:
  br label %loop
loop:
  %iv = phi i32 [ 1, %entry ], [ %next, %loop ]
  store i32 %iv, ptr %out
  %next = add nuw nsw i32 %iv, 3
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp samesign ugt i32 %iv, 3068
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

; The final nuw increment from -1 to zero is poison. The original loop
; branches on -1 and never consumes the increment on that iteration.
define void @negative_start(ptr %out) "java-method" {
; CHECK-LABEL: @negative_start(
; CHECK: %batch.tick = phi i64
; CHECK: %next = add nuw i32 %iv, 1
; CHECK: %more = icmp slt i32 %iv, -1
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
entry:
  br label %loop
loop:
  %iv = phi i32 [ -2048, %entry ], [ %next, %loop ]
  store volatile i32 %iv, ptr %out
  %next = add nuw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %iv) ]
  %more = icmp slt i32 %iv, -1
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; Even with a nonnegative start, the last signed update can wrap.
define void @last_signed_wrap(ptr %out) "java-method" {
; CHECK-LABEL: @last_signed_wrap(
; CHECK: %batch.tick = phi i64
; CHECK: %next = add nuw i32 %iv, 2
; CHECK: %more = icmp slt i32 %iv, 2147483645
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add nuw i32 %iv, 2
  store volatile i32 %next, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %iv, 2147483645
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; Zero interval still needs an independently bounded long batch. Retain
; its relational clamp for the long counted loop coverage proof.
define void @static_long(ptr %out) "java-method" {
; CHECK-LABEL: @static_long(
; CHECK: %more = icmp slt i64 %next, %outer.inner.limit
; CHECK: %outer.batch.chunk = call i64 @llvm.umin.i64(i64 %outer.batch.dist, i64 2000)
; LONG-LABEL: @static_long(
; LONG: %more = icmp slt i64 %next, %outer.inner.limit
; LONG: %outer.batch.chunk = call i64 @llvm.umin.i64(i64 %outer.batch.dist, i64 2147483644)
; LONG: loop.outer.poll:
; LONG-NEXT: call hotspotcc void @jeandle.safepoint_poll() #{{[0-9]+}} [ "deopt"(i64 %outer.iv.next) ]
entry:
  br label %loop
loop:
  %iv = phi i64 [ 0, %entry ], [ %next, %loop ]
  %next = add nuw nsw i64 %iv, 2
  store i64 %next, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %more = icmp slt i64 %next, 20000000000
  br i1 %more, label %loop, label %exit
exit:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 0) ]
  ret void
}

!java-method-compilation = !{}
