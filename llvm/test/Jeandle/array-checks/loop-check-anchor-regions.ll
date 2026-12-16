; RUN: opt -passes='jeandle-loop-check-anchor-absorption' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='require<memoryssa>,jeandle-loop-check-anchor-absorption,verify<memoryssa>' -verify-memoryssa -disable-output %s

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)

; The first loop cannot acquire the second loop's recovery responsibility.
define i32 @sequential(ptr noundef %a, ptr noundef %b, i32 %n) {
; CHECK-LABEL: define i32 @sequential(
; CHECK: entry:
; CHECK: icmp ne ptr %a, null
; CHECK-NOT: icmp ne ptr %b, null
; CHECK: br i1 {{.*}}, label %first, label %first.fail, !jeandle.loop.anchor
; CHECK: first:
; CHECK: br i1 true, label %first.body, label %fail
; CHECK: second.entry:
; CHECK: icmp ne ptr %b, null
; CHECK: br i1 {{.*}}, label %second, label %second.fail, !jeandle.loop.anchor
; CHECK: second:
; CHECK: br i1 true, label %second.body, label %fail
entry:
  %am = call i1 @jeandle.loop.anchor.condition()
  br i1 %am, label %first, label %first.fail, !jeandle.loop.anchor !0
first:
  %i = phi i32 [0, %entry], [%in, %first.body]
  %ac = icmp ne ptr %a, null
  %aw = call i1 @llvm.experimental.widenable.condition()
  %ag = and i1 %ac, %aw
  br i1 %ag, label %first.body, label %fail
first.body:
  %in = add i32 %i, 1
  %im = icmp slt i32 %in, %n
  br i1 %im, label %first, label %second.entry
second.entry:
  %bm = call i1 @jeandle.loop.anchor.condition()
  br i1 %bm, label %second, label %second.fail, !jeandle.loop.anchor !1
second:
  %j = phi i32 [0, %second.entry], [%jn, %second.body]
  %bc = icmp ne ptr %b, null
  %bw = call i1 @llvm.experimental.widenable.condition()
  %bg = and i1 %bc, %bw
  br i1 %bg, label %second.body, label %fail
second.body:
  %jn = add i32 %j, 1
  %jm = icmp slt i32 %jn, %n
  br i1 %jm, label %second, label %done
done:
  ret i32 %jn
first.fail:
  %r0 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 0)]
  ret i32 %r0
second.fail:
  %r1 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 1)]
  ret i32 %r1
fail:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"()]
  ret i32 %r2
}

; A closed middle loop blocks its checks from the outer checkpoint, while
; its open descendant remains usable. Code after the middle loop is outer.
define i32 @closed_middle(ptr noundef %a, ptr noundef %b, i32 %n) {
; CHECK-LABEL: define i32 @closed_middle(
; CHECK: entry:
; CHECK: icmp ne ptr %b, null
; CHECK-NOT: icmp ne ptr %a, null
; CHECK: outer:
; CHECK: %middle.marker = call i1 @jeandle.loop.anchor.condition()
; CHECK-NEXT: br i1 %middle.marker, label %middle, label %middle.fail
; CHECK: middle:
; CHECK: icmp ne ptr %a, null
; CHECK: %inner.marker = call i1 @jeandle.loop.anchor.condition()
; CHECK: inner:
; CHECK: br i1 true, label %inner.body, label %fail
; CHECK: outer.guard:
; CHECK: br i1 true, label %outer.body, label %fail
entry:
  %outer.marker = call i1 @jeandle.loop.anchor.condition()
  br i1 %outer.marker, label %outer, label %outer.fail, !jeandle.loop.anchor !0
outer:
  %k = phi i32 [0, %entry], [%kn, %outer.body]
  %middle.marker = call i1 @jeandle.loop.anchor.condition()
  br i1 %middle.marker, label %middle, label %middle.fail, !jeandle.loop.anchor !2
middle:
  %j = phi i32 [0, %outer], [%jn, %middle.body]
  %inner.marker = call i1 @jeandle.loop.anchor.condition()
  br i1 %inner.marker, label %inner, label %inner.fail, !jeandle.loop.anchor !1
inner:
  %i = phi i32 [0, %middle], [%in, %inner.body]
  %ac = icmp ne ptr %a, null
  %aw = call i1 @llvm.experimental.widenable.condition()
  %ag = and i1 %ac, %aw
  br i1 %ag, label %inner.body, label %fail
inner.body:
  %in = add i32 %i, 1
  %im = icmp slt i32 %in, %n
  br i1 %im, label %inner, label %middle.body
middle.body:
  %jn = add i32 %j, 1
  %jm = icmp slt i32 %jn, %n
  br i1 %jm, label %middle, label %outer.guard
outer.guard:
  %bc = icmp ne ptr %b, null
  %bw = call i1 @llvm.experimental.widenable.condition()
  %bg = and i1 %bc, %bw
  br i1 %bg, label %outer.body, label %fail
outer.body:
  %kn = add i32 %k, 1
  %km = icmp slt i32 %kn, %n
  br i1 %km, label %outer, label %done
done:
  ret i32 %kn
outer.fail:
  %r0 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 0)]
  ret i32 %r0
middle.fail:
  %r1 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 1)]
  ret i32 %r1
inner.fail:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 2)]
  ret i32 %r2
fail:
  %r3 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"()]
  ret i32 %r3
}

; A rotated inner checkpoint has a copy outside the outer loop and one inside.
; The outer loop's ownership must skip both copies and reach its own checkpoint.
define i32 @rotated(ptr noundef %a, i32 %n) {
; CHECK-LABEL: define i32 @rotated(
; CHECK: entry:
; CHECK: icmp ne ptr %a, null
; CHECK: inner.first:
; CHECK: %first = call i1 @jeandle.loop.anchor.condition()
; CHECK-NEXT: br i1 %first, label %outer, label %inner.fail
; CHECK: outer.guard:
; CHECK: br i1 true, label %outer.latch, label %fail
entry:
  %om = call i1 @jeandle.loop.anchor.condition()
  br i1 %om, label %inner.first, label %outer.fail, !jeandle.loop.anchor !0
inner.first:
  %first = call i1 @jeandle.loop.anchor.condition()
  br i1 %first, label %outer, label %inner.fail, !jeandle.loop.anchor !1
outer:
  %k = phi i32 [0, %inner.first], [%kn, %inner.next]
  br label %inner
inner:
  %i = phi i32 [0, %outer], [%in, %inner]
  %in = add i32 %i, 1
  %im = icmp slt i32 %in, %n
  br i1 %im, label %inner, label %outer.guard
outer.guard:
  %ac = icmp ne ptr %a, null
  %aw = call i1 @llvm.experimental.widenable.condition()
  %ag = and i1 %ac, %aw
  br i1 %ag, label %outer.latch, label %fail
outer.latch:
  %kn = add i32 %k, 1
  %km = icmp slt i32 %kn, %n
  br i1 %km, label %inner.next, label %done
inner.next:
  %next = call i1 @jeandle.loop.anchor.condition()
  br i1 %next, label %outer, label %inner.fail, !jeandle.loop.anchor !1
done:
  ret i32 %kn
outer.fail:
  %r0 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 0)]
  ret i32 %r0
inner.fail:
  %r1 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 1)]
  ret i32 %r1
fail:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"()]
  ret i32 %r2
}

!0 = !{i1 true, i32 0, i32 0}
!1 = !{i1 true, i32 10, i32 10}
!2 = !{i1 false, i32 5, i32 5}

; A closed loop that has been fully unrolled no longer has LoopInfo ownership.
; Its dominated remainder must still block movement into the enclosing loop.
define i32 @closed_unrolled(ptr noundef %a, i32 %n) {
; CHECK-LABEL: define i32 @closed_unrolled(
; CHECK: entry:
; CHECK: %om = call i1 @jeandle.loop.anchor.condition()
; CHECK-NEXT: br i1 %om, label %outer, label %outer.fail
; CHECK: straight:
; CHECK: %ac = icmp ne ptr %a, null
; CHECK: br i1 %ag, label %outer.body, label %fail
entry:
  %om = call i1 @jeandle.loop.anchor.condition()
  br i1 %om, label %outer, label %outer.fail, !jeandle.loop.anchor !0
outer:
  %i = phi i32 [0, %entry], [%next, %outer.body]
  %cm = call i1 @jeandle.loop.anchor.condition()
  br i1 %cm, label %straight, label %closed.fail, !jeandle.loop.anchor !2
straight:
  %ac = icmp ne ptr %a, null
  %aw = call i1 @llvm.experimental.widenable.condition()
  %ag = and i1 %ac, %aw
  br i1 %ag, label %outer.body, label %fail
outer.body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %outer, label %done
done:
  ret i32 %next
outer.fail:
  %r0 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 0)]
  ret i32 %r0
closed.fail:
  %r1 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 %i)]
  ret i32 %r1
fail:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"()]
  ret i32 %r2
}
