; RUN: opt -passes='jeandle-loop-check-anchor-absorption' -verify-each -S %s | FileCheck %s --check-prefix=ABSORB
; RUN: opt -passes='jeandle-lower-loop-check-anchors,instcombine,simplifycfg' -verify-each -S %s | FileCheck %s --check-prefix=LOWER
; RUN: opt -passes='require<memoryssa>,jeandle-loop-check-anchor-absorption,verify<memoryssa>' -verify-memoryssa -disable-output %s

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)

; Absorption must move the real comparison into the checkpoint while restoring
; the opaque marker; lowering must remove every synthetic call.
define i32 @single(ptr noundef %a, i32 %n) {
; ABSORB-LABEL: define i32 @single(
; ABSORB: entry:
; ABSORB: icmp ne ptr %a, null
; ABSORB: call i1 @jeandle.loop.anchor.condition()
; ABSORB: br i1 {{.*}}, label %loop, label %anchor.fail, !jeandle.loop.anchor
; ABSORB: loop:
; ABSORB: br i1 true, label %body, label %fail
; LOWER-LABEL: define i32 @single(
; LOWER-NOT: call i1 @jeandle.loop.anchor.condition
; LOWER: ret i32
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %loop, label %anchor.fail, !jeandle.loop.anchor !0
loop:
  %i = phi i32 [0, %entry], [%next, %body]
  %ok = icmp ne ptr %a, null
  %wc = call i1 @llvm.experimental.widenable.condition()
  %check = and i1 %ok, %wc
  br i1 %check, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %next
anchor.fail:
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %a, i32 0)]
  ret i32 %ar
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"(ptr %a, i32 %i)]
  ret i32 %r
}

; A missing branch marker disables absorption and still lowers all markers.
define i32 @marker_lost(ptr noundef %a) {
; ABSORB-LABEL: define i32 @marker_lost(
; ABSORB-SAME: ) #[[DISABLED:[0-9]+]]
; ABSORB-NOT: call i1 @jeandle.loop.anchor.condition
; ABSORB: br i1 true
; LOWER-LABEL: define i32 @marker_lost(
; LOWER-NOT: call i1 @jeandle.loop.anchor.condition
; LOWER: ret i32 1
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %done, label %fail
done:
  ret i32 1
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %a)]
  ret i32 %r
}

; Copies sharing a failure block must agree on whether it is open.
define i32 @conflicting_permissions() {
; ABSORB-LABEL: define i32 @conflicting_permissions(
; ABSORB-SAME: ) #[[DISABLED]]
; ABSORB-NOT: call i1 @jeandle.loop.anchor.condition
; ABSORB: ret i32 1
entry:
  %open = call i1 @jeandle.loop.anchor.condition()
  br i1 %open, label %copy, label %fail, !jeandle.loop.anchor !0
copy:
  %closed = call i1 @jeandle.loop.anchor.condition()
  br i1 %closed, label %done, label %fail, !jeandle.loop.anchor !1
done:
  ret i32 1
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %r
}
; ABSORB: attributes #[[DISABLED]] = { "jeandle-anchor-absorption-disabled" }
!0 = !{i1 true, i32 0, i32 0}
!1 = !{i1 false, i32 0, i32 0}
