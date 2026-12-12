; RUN: opt -passes='loop-simplify,lcssa,jeandle-long-counted-loop,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal -verify-each -S %s | FileCheck %s
; RUN: opt -passes=jeandle-long-counted-loop -jeandle-loop-strip-mining-iter=1000 -S %s | FileCheck %s --check-prefix=OFF

declare hotspotcc void @jeandle.safepoint_poll()

define i64 @long_counted(i64 noundef %n, i64 %seed) "java-method" {
entry:
  %enter = icmp sgt i64 %n, 0
  br i1 %enter, label %preheader, label %done
preheader:
  br label %loop
loop:
  %i = phi i64 [ 0, %preheader ], [ %next, %loop ]
  %x = phi i64 [ %seed, %preheader ], [ %value, %loop ]
  %product = mul i64 %x, 107
  %value = xor i64 %product, %i
  %next = add nsw i64 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next, i64 %value) ]
  %more = icmp slt i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  %result = phi i64 [ %value, %loop ]
  br label %done
done:
  %r = phi i64 [ %seed, %entry ], [ %result, %exit ]
  ret i64 %r
}
; CHECK-LABEL: @long_counted(
; CHECK: loop:
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: 2147483645
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() {{.*}}"deopt"(i64 %outer.iv.next, i64 %x.outer.next)
; OFF-LABEL: @long_counted(
; OFF-NOT: loop.outer
; OFF: call hotspotcc void @jeandle.safepoint_poll

define void @large_stride(i64 noundef %n, ptr %p) "java-method" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  store volatile i64 %i, ptr %p
  %next = add nsw i64 %i, 4294967298
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %more = icmp slt i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}
; CHECK-LABEL: @large_stride(
; CHECK-NOT: .outer
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
!java-method-compilation = !{}

; An invariant SCEV does not make the actual definition available in the
; preheader. Leave this loop intact until LICM has hoisted the limit.
; CHECK-LABEL: @in_loop_bound(
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: %limit = add i64 %n, 3
; CHECK: %more = icmp slt i64 %next, %limit
define i64 @in_loop_bound(i64 noundef %n, ptr %out) "java-method" {
entry:
  br label %loop
loop:
  %iv = phi i64 [0, %entry], [%next, %loop]
  store volatile i64 %iv, ptr %out
  %next = add nsw i64 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %next) ]
  %limit = add i64 %n, 3
  %more = icmp slt i64 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret i64 %next
}
