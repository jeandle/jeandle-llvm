; RUN: opt -passes='loop-simplify,lcssa,safepoint-strip-mining<strip-mining>,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -verify-each -S %s | FileCheck %s
;
; An early exit can leave a check in every iteration. The outer guard
; proves a positive distance even for a signed interval straddling zero.
declare hotspotcc void @jeandle.safepoint_poll()

define i32 @checked(i32 noundef %from, i32 noundef %end, ptr %a) "java-method" {
; CHECK-LABEL: define i32 @checked(
; CHECK: %outer.batch.dist = sub i32 %end, %outer.iv
; CHECK: call i32 @llvm.umin.i32(i32 %outer.batch.dist, i32 1000)
; CHECK: %outer.inner.limit = add nsw i32
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
entry:
  %enter = icmp slt i32 %from, %end
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %from, %preheader ], [ %next, %body ]
  %len = load atomic i32, ptr %a unordered, align 4
  %idx = and i32 %i, 7
  %ok = icmp ult i32 %idx, %len
  br i1 %ok, label %body, label %fail
body:
  %next = add nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %end
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 0
}

define i32 @checked_reverse(i32 noundef %from, i32 noundef %end, ptr %a) "java-method" {
; CHECK-LABEL: define i32 @checked_reverse(
; CHECK: %more = icmp ne i32 %inner.tick.next, %outer.batch.trips
; CHECK: %outer.batch.dist = sub i32 %outer.iv, %end
; CHECK: call i32 @llvm.umin.i32(i32 %outer.batch.dist, i32 1000)
; CHECK: %outer.batch.trips = call i32 @llvm.umax.i32
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
entry:
  %enter = icmp sgt i32 %from, %end
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ %from, %preheader ], [ %next, %body ]
  %len = load atomic i32, ptr %a unordered, align 4
  %idx = and i32 %i, 7
  %ok = icmp ult i32 %idx, %len
  br i1 %ok, label %body, label %fail
body:
  %next = add nsw i32 %i, -1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sgt i32 %next, %end
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 0
}

!java-method-compilation = !{}
