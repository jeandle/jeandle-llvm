; RUN: opt -S -verify-each -passes='loop-simplify,lcssa,jeandle-long-counted-loop,jeandle-check-loop-unroll-policy' -jeandle-loop-strip-mining-iter=0 %s | FileCheck %s
; RUN: sed 's/!prof !1$/!prof !1, !llvm.loop !2/' %s | opt -S -verify-each -passes='loop-simplify,lcssa,jeandle-long-counted-loop,jeandle-check-loop-unroll-policy' -jeandle-loop-strip-mining-iter=0 | FileCheck %s --check-prefix=USER

; A short trip estimate on a long batch must not force the short-array
; unroll policy. Only the original inner loop gets the batch limit.
; CHECK-LABEL: define i64 @long_counted(
; CHECK: br i1 %more, label %loop, label %loop.outer.latch, {{.*}}!llvm.loop ![[LOOP:[0-9]+]]
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: ![[LOOP]] = distinct !{![[LOOP]], ![[BOUND:[0-9]+]]}
; CHECK: ![[BOUND]] = !{!"jeandle.long.counted.inner", i32 4096}

; A caller's remainder directives survive unchanged.
; USER-LABEL: define i64 @long_counted(
; USER: br i1 %more, label %loop, label %loop.outer.latch, {{.*}}!llvm.loop ![[LOOP:[0-9]+]]
; USER: ![[LOOP]] = distinct !{![[LOOP]], ![[FOLLOW:[0-9]+]], ![[BOUND:[0-9]+]]}
; USER: ![[FOLLOW]] = !{!"llvm.loop.unroll.followup_remainder", ![[OPTION:[0-9]+]]}
; USER: ![[OPTION]] = !{!"llvm.loop.unroll.count", i32 2}
; USER: ![[BOUND]] = !{!"jeandle.long.counted.inner", i32 4096}

declare hotspotcc void @jeandle.safepoint_poll()

define i64 @long_counted(i64 noundef %n, i64 %seed, ptr addrspace(1) %arr) "java-method" {
entry:
  %enter = icmp sgt i64 %n, 0
  br i1 %enter, label %preheader, label %done
preheader:
  br label %loop
loop:
  %i = phi i64 [ 0, %preheader ], [ %next, %loop ]
  %x = phi i64 [ %seed, %preheader ], [ %value, %loop ]
  %ptr = getelementptr i64, ptr addrspace(1) %arr, i64 %i
  %v = load i64, ptr addrspace(1) %ptr, !jeandle.array.access !0
  %product = mul i64 %x, %v
  %value = xor i64 %product, %i
  %next = add nsw i64 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next, i64 %value) ]
  %more = icmp slt i64 %next, %n
  br i1 %more, label %loop, label %exit, !prof !1
exit:
  %result = phi i64 [ %value, %loop ]
  br label %done
done:
  %r = phi i64 [ %seed, %entry ], [ %result, %exit ]
  ret i64 %r
}
!java-method-compilation = !{}
!0 = !{i32 23}
!1 = !{!"branch_weights", i32 3, i32 1}
!2 = distinct !{!2, !3}
!3 = !{!"llvm.loop.unroll.followup_remainder", !4}
!4 = !{!"llvm.loop.unroll.count", i32 2}
