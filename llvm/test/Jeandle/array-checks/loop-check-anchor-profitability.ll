; RUN: opt -passes='jeandle-loop-check-anchor-absorption' -pass-remarks-missed=jeandle-loop-check-anchors -disable-output %s 2>&1 | FileCheck %s --check-prefix=REMARK
; REMARK: profitability
; RUN: opt -passes='jeandle-loop-check-anchor-absorption' -verify-each -S %s | FileCheck %s

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)

; Ordinary branch profile makes the check execute less than once per entry.
; Hiding it must be temporary: its exact widenable condition is restored.
define i32 @cold(ptr noundef %a, i1 %use, i32 %n) {
; CHECK-LABEL: define i32 @cold(
; CHECK: %anchor = call i1 @jeandle.loop.anchor.condition()
; CHECK-NEXT: br i1 %anchor, label %loop, label %anchor.fail
; CHECK: check:
; CHECK: %ok = icmp ne ptr %a, null
; CHECK: %wc = call i1 @llvm.experimental.widenable.condition()
; CHECK: %g = and i1 %ok, %wc
; CHECK-NEXT: br i1 %g, label %body, label %fail
entry:
  %anchor = call i1 @jeandle.loop.anchor.condition()
  br i1 %anchor, label %loop, label %anchor.fail, !jeandle.loop.anchor !0
loop:
  %i = phi i32 [0, %entry], [%next, %body]
  br i1 %use, label %check, label %body, !prof !1
check:
  %ok = icmp ne ptr %a, null
  %wc = call i1 @llvm.experimental.widenable.condition()
  %g = and i1 %ok, %wc
  br i1 %g, label %body, label %fail, !prof !3
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done, !prof !2
done:
  ret i32 %next
anchor.fail:
  %ar = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %a)]
  ret i32 %ar
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"(ptr %a)]
  ret i32 %r
}
!0 = !{i1 true, i32 0, i32 0}
!1 = !{!"branch_weights", i32 1, i32 1000000}
!2 = !{!"branch_weights", i32 10, i32 1}
!3 = !{!"branch_weights", i32 1048575, i32 1}
