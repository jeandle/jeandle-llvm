; RUN: opt -passes='jeandle-loop-check-anchor-maintenance' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='jeandle-loop-check-anchor-absorption' -pass-remarks-missed=jeandle-loop-check-anchors -disable-output %s 2>&1 | FileCheck %s --check-prefix=REMARK
; REMARK: no-owned-loop

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i32 @llvm.experimental.deoptimize.i32(...)
declare void @effect()

; The call precedes the second copy, but follows the first closed boundary.
; Pruning the entire group would expose future inlined checks to the outer
; checkpoint. Both copies share recovery state and remain conservative.
define i32 @closed_copies(i32 %n) {
; CHECK-LABEL: define i32 @closed_copies(
; CHECK: %c0 = call i1 @jeandle.loop.anchor.condition()
; CHECK-NEXT: br i1 %c0, label %latercopy, label %closedfail, !jeandle.loop.anchor
; CHECK: latercopy:
; CHECK-NEXT: call void @effect()
; CHECK-NEXT: %c1 = call i1 @jeandle.loop.anchor.condition()
; CHECK-NEXT: br i1 %c1, label %body, label %closedfail, !jeandle.loop.anchor
entry:
  %om = call i1 @jeandle.loop.anchor.condition()
  br i1 %om, label %loop, label %outerfail, !jeandle.loop.anchor !0
loop:
  %i = phi i32 [0, %entry], [%next, %body]
  %c0 = call i1 @jeandle.loop.anchor.condition()
  br i1 %c0, label %latercopy, label %closedfail, !jeandle.loop.anchor !1
latercopy:
  call void @effect()
  %c1 = call i1 @jeandle.loop.anchor.condition()
  br i1 %c1, label %body, label %closedfail, !jeandle.loop.anchor !1
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
outerfail:
  %o = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %o
closedfail:
  %c = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %c
}

; The same boundary can be crossed again on the next containing-loop iteration.
; Its prefix is therefore after an earlier execution of the checkpoint too.
define i32 @revisited_copy(i32 %n) {
; CHECK-LABEL: define i32 @revisited_copy(
; CHECK: loop:
; CHECK: call void @effect()
; CHECK-NEXT: %closed = call i1 @jeandle.loop.anchor.condition()
; CHECK-NEXT: br i1 %closed, label %body, label %closedfail, !jeandle.loop.anchor
entry:
  %om = call i1 @jeandle.loop.anchor.condition()
  br i1 %om, label %loop, label %outerfail, !jeandle.loop.anchor !0
loop:
  %i = phi i32 [0, %entry], [%next, %body]
  call void @effect()
  %closed = call i1 @jeandle.loop.anchor.condition()
  br i1 %closed, label %body, label %closedfail, !jeandle.loop.anchor !1
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
outerfail:
  %o = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %o
closedfail:
  %c = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %c
}
!0 = !{i1 true, i32 0, i32 0}
!1 = !{i1 false, i32 10, i32 10}

; An open checkpoint whose loop vanished is not an absorption target.
define i32 @open_unowned() {
entry:
  %open = call i1 @jeandle.loop.anchor.condition()
  br i1 %open, label %done, label %fail, !jeandle.loop.anchor !0
done:
  ret i32 0
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %r
}

; Calls before mutually exclusive copies precede every applicable boundary.
; They must not keep the empty common loop's checkpoints alive.
define i32 @prefix_before_all_copies(i1 %choose, i32 %n) {
; CHECK-LABEL: define i32 @prefix_before_all_copies(
; CHECK: left:
; CHECK-NEXT: call void @effect()
; CHECK-NEXT: br i1 true, label %join, label %fail
; CHECK: right:
; CHECK-NEXT: call void @effect()
; CHECK-NEXT: br i1 true, label %join, label %fail
entry:
  br i1 %choose, label %left, label %right
left:
  call void @effect()
  %c0 = call i1 @jeandle.loop.anchor.condition()
  br i1 %c0, label %join, label %fail, !jeandle.loop.anchor !1
right:
  call void @effect()
  %c1 = call i1 @jeandle.loop.anchor.condition()
  br i1 %c1, label %join, label %fail, !jeandle.loop.anchor !1
join:
  br label %loop
loop:
  %i = phi i32 [0, %join], [%next, %loop]
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret i32 %next
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"()]
  ret i32 %r
}
