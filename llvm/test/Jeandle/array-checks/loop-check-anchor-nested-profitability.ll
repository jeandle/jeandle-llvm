; RUN: opt -passes='jeandle-loop-check-anchor-absorption,jeandle-loop-check-anchor-absorption' -verify-each -S %s | FileCheck %s --check-prefix=COLD
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s --check-prefix=FULL
; RUN: sed 's/i32 1, i32 1000000/i32 1000000, i32 1/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=HOT
;
; An unrelated outer bounds check keeps the second round active. Reconsider
; the inner null check at the frequency of its new location each round.
; COLD-LABEL: define i32 @nested(
; COLD-NOT: icmp {{eq|ne}} ptr %a, null
; COLD: call i1 @rare
; COLD: icmp {{eq|ne}} ptr %a, null
; COLD: label %inner.fail
; Loop unswitching may split on null at entry. The null version must still
; reach the rare branch before taking the inner trap.
; FULL-LABEL: define i32 @nested(
; FULL-NOT: label %outer.fail
; FULL: call i1 @rare
; FULL-NEXT: br i1 {{.*}}, label %inner.fail,
; HOT-LABEL: define i32 @nested(
; HOT: entry:
; HOT-NEXT: {{.*}}icmp eq ptr %a, null
; HOT-NEXT: br i1 {{.*}}, label %outer.fail,

declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare i1 @rare(i32)
declare void @effect(ptr, i32, i32)

define i32 @nested(ptr noundef %a, i32 noundef %n, i32 noundef %limit) {
entry:
  %om = call i1 @jeandle.loop.anchor.condition()
  br i1 %om, label %outer, label %outer.fail, !jeandle.loop.anchor !0
outer:
  %i = phi i32 [0, %entry], [%in, %outer.latch]
  %ic = icmp ult i32 %i, %limit
  %iw = call i1 @llvm.experimental.widenable.condition()
  %ig = and i1 %ic, %iw
  br i1 %ig, label %outer.body, label %fail, !prof !3
outer.body:
  %use = call i1 @rare(i32 %i)
  br i1 %use, label %inner.pre, label %outer.latch, !prof !4
inner.pre:
  %im = call i1 @jeandle.loop.anchor.condition()
  br i1 %im, label %inner, label %inner.fail, !jeandle.loop.anchor !1
inner:
  %j = phi i32 [0, %inner.pre], [%jn, %inner.latch]
  %nc = icmp ne ptr %a, null
  %nw = call i1 @llvm.experimental.widenable.condition()
  %ng = and i1 %nc, %nw
  br i1 %ng, label %inner.latch, label %fail, !prof !3
inner.latch:
  call void @effect(ptr %a, i32 %i, i32 %j)
  %jn = add i32 %j, 1
  %jm = icmp slt i32 %jn, %n
  br i1 %jm, label %inner, label %outer.latch, !prof !2
outer.latch:
  %in = add i32 %i, 1
  %more = icmp slt i32 %in, %n
  br i1 %more, label %outer, label %done, !prof !2
done:
  ret i32 %in
outer.fail:
  %r0 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %a, i32 0)]
  ret i32 %r0
inner.fail:
  %r1 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(ptr %a, i32 %i)]
  ret i32 %r1
fail:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"()]
  ret i32 %r2
}
!0 = !{i1 true, i32 0, i32 0}
!1 = !{i1 true, i32 10, i32 10}
!2 = !{!"branch_weights", i32 10, i32 1}
!3 = !{!"branch_weights", i32 1048575, i32 1}
!4 = !{!"branch_weights", i32 1, i32 1000000}
!java-method-compilation = !{}
