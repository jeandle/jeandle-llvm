; RUN: opt -passes='safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -jeandle-loop-strip-mining-iter=4 -verify-each -S %s | FileCheck %s

; CHECK-LABEL: @split_update(
; CHECK: inner:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i8 %next) ]
; CHECK: latch:
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll()
; At base=127 the signed i8 update wraps to -128. It takes 256 iterations
; before %next reaches +127 and leaves. Only adding zero is marked nsw.
declare hotspotcc void @jeandle.safepoint_poll()
define void @split_update(i8 noundef %base, i1 noundef %repeat) "java-method" {
entry:
  br label %outer
outer:
  %limit = add nsw i8 %base, 0
  br label %inner
inner:
  %iv = phi i8 [ %base, %outer ], [ %next, %inner ]
  %raw = add i8 %iv, 1
  %next = add nsw i8 %raw, 0
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i8 %next) ]
  %keep = icmp slt i8 %next, %limit
  br i1 %keep, label %inner, label %latch
latch:
  call hotspotcc void @jeandle.safepoint_poll() #0 [ "deopt"() ]
  br i1 %repeat, label %outer, label %exit
exit:
  ret void
}
; A bitwise identity also preserves the modular SCEV but carries no wrap flags.
; CHECK-LABEL: @bitwise_update(
; CHECK: inner:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i8 %next) ]
define void @bitwise_update(i8 noundef %base, i1 noundef %repeat) "java-method" {
entry:
  br label %outer
outer:
  %limit = add nsw i8 %base, 0
  br label %inner
inner:
  %iv = phi i8 [ %base, %outer ], [ %next, %inner ]
  %raw = add i8 %iv, 1
  %next = xor i8 %raw, 0
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i8 %next) ]
  %keep = icmp slt i8 %next, %limit
  br i1 %keep, label %inner, label %latch
latch:
  call hotspotcc void @jeandle.safepoint_poll() #0 [ "deopt"() ]
  br i1 %repeat, label %outer, label %exit
exit:
  ret void
}
attributes #0 = { "jeandle.strip-mined-poll" }
!java-method-compilation = !{}
