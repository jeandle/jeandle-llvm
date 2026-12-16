; RUN: opt -passes='jeandle-loop-check-anchor-maintenance,simplifycfg' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='early-cse,loop-simplify,loop-mssa(licm),jeandle-loop-check-anchor-absorption' -verify-each -S %s | FileCheck %s --check-prefix=OPAQUE

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare void @effect()
declare hotspotcc void @jeandle.safepoint_poll() nounwind

; Empty checkpoints must not keep an otherwise dead loop alive before PEA.
define i32 @empty(i32 %n) {
; CHECK-LABEL: define i32 @empty(
; CHECK-NOT: call i1 @jeandle.loop.anchor.condition
; CHECK-NOT: deoptimize
; CHECK: ret i32
; OPAQUE-LABEL: define i32 @empty(
; OPAQUE: call i1 @jeandle.loop.anchor.condition()
; OPAQUE: loop:
entry:
  %a = call i1 @jeandle.loop.anchor.condition()
  br i1 %a, label %loop, label %fail, !jeandle.loop.anchor !0
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %r
}

; A poll needs its own deopt state but cannot introduce checked accesses.
define i32 @poll_only(i32 %n) {
; CHECK-LABEL: define i32 @poll_only(
; CHECK-NOT: call i1 @jeandle.loop.anchor.condition
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i) ]
; CHECK-NOT: deoptimize
; CHECK: ret i32 %next
entry:
  %a = call i1 @jeandle.loop.anchor.condition()
  br i1 %a, label %loop, label %fail, !jeandle.loop.anchor !0
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i) ]
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %r
}

; Unknown calls can introduce checks through inlining; retain the boundary.
define i32 @unknown(i32 %n) {
; CHECK-LABEL: define i32 @unknown(
; CHECK: call i1 @jeandle.loop.anchor.condition()
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i) ]
; CHECK: call void @effect()
; OPAQUE-LABEL: define i32 @unknown(
; OPAQUE: call i1 @jeandle.loop.anchor.condition()
entry:
  %a = call i1 @jeandle.loop.anchor.condition()
  br i1 %a, label %loop, label %fail, !jeandle.loop.anchor !1
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i) ]
  call void @effect()
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %r
}
!0 = !{i1 true, i32 0, i32 0}
!1 = !{i1 false, i32 0, i32 0}

declare noalias nonnull ptr addrspace(1) @jeandle.new_instance()

; A potentially useful closed boundary cannot force conditional virtual state
; to materialize. Disable absorption before erasing that boundary.
define i32 @conditional_virtual(i1 %choose, i32 %n) {
; CHECK-LABEL: define i32 @conditional_virtual(
; CHECK-SAME: ) #[[DISABLED:[0-9]+]]
; CHECK-NOT: call i1 @jeandle.loop.anchor.condition
; CHECK: call void @effect()
; CHECK: ret i32
entry:
  %allocation = call ptr addrspace(1) @jeandle.new_instance()
  %state = select i1 %choose, ptr addrspace(1) %allocation, ptr addrspace(1) null
  %a = call i1 @jeandle.loop.anchor.condition()
  br i1 %a, label %loop, label %fail, !jeandle.loop.anchor !1
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  call void @effect()
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr addrspace(1) %state)]
  ret i32 %r
}

; A poll alone cannot make the conditional state disable absorption.
define i32 @conditional_empty(i1 %choose, i32 %n) {
; CHECK-LABEL: define i32 @conditional_empty(
; CHECK-SAME: ) {
; CHECK-NOT: call i1 @jeandle.loop.anchor.condition
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i) ]
; CHECK-NOT: deoptimize
; CHECK: ret i32
entry:
  %allocation = call ptr addrspace(1) @jeandle.new_instance()
  %state = select i1 %choose, ptr addrspace(1) %allocation, ptr addrspace(1) null
  %a = call i1 @jeandle.loop.anchor.condition()
  br i1 %a, label %loop, label %fail, !jeandle.loop.anchor !1
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i) ]
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr addrspace(1) %state)]
  ret i32 %r
}
; CHECK: attributes #[[DISABLED]] = { "jeandle-anchor-absorption-disabled" }
