; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=1000 -passes='function(loop-simplify,lcssa,safepoint-poll-elimination<early>,safepoint-strip-mining<strip-mining>,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>)' -S %s | FileCheck %s
; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=1000 -jeandle-safepoint-max-work=0 -passes='function(loop-simplify,lcssa,safepoint-poll-elimination<early>,safepoint-strip-mining<strip-mining>,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>)' -S %s | FileCheck %s --check-prefix=BUDGET

declare hotspotcc void @jeandle.safepoint_poll()
declare hotspotcc void @java_method()

; The first loop has a backedge path without any poll: no plan can make it
; covered. The second loop reaches a call on every backedge path, so its own
; poll is redundant whatever the first loop looks like.
define void @sibling_keeps_plan(ptr %a, i32 %n, i64 %m, i1 %g) "java-method" {
; CHECK-LABEL: define void @sibling_keeps_plan(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; BUDGET-LABEL: define void @sibling_keeps_plan(
; BUDGET: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %h1
h1:                                  ; no poll on its only backedge
  %i = phi i32 [0,%entry],[%in,%h1]
  %p = getelementptr i32, ptr %a, i32 %i
  store i32 %i, ptr %p
  %in = add i32 %i, 1
  %c1 = icmp ult i32 %in, %n
  br i1 %c1, label %h1, label %ph2
ph2:
  br label %h2
h2:                                  ; a call on every path
  %j = phi i64 [0,%ph2],[%jn,%l]
  br i1 %g, label %body1, label %body2
body1:
  call hotspotcc void @java_method() ["deopt"(i64 %j)]
  br label %l
body2:
  call hotspotcc void @java_method() ["deopt"(i64 %j)]
  br label %l
l:
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i64 %j)]
  %jn = add i64 %j, 1
  %c2 = icmp slt i64 %jn, %m
  br i1 %c2, label %h2, label %x
x:
  ret void
}

; One backedge of the first loop is poll-free. The loop keeps its poll, and
; the sibling's plan is applied on its own.
define void @own_polls_kept(ptr %a, i64 %m, i1 %g) "java-method" {
; CHECK-LABEL: define void @own_polls_kept(
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %j) ]
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %h3
h3:
  %j = phi i64 [0,%entry],[%jn,%l1],[%j2,%l2]
  br i1 %g, label %l1, label %l2
l1:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %j) ]
  %jn = add i64 %j, 1
  %c1 = icmp slt i64 %jn, %m
  br i1 %c1, label %h3, label %ph4
l2:
  %j2 = add i64 %j, 1
  %c2 = icmp slt i64 %j2, %m
  br i1 %c2, label %h3, label %ph4
ph4:
  br label %h4
h4:
  %k = phi i64 [0,%ph4],[%kn,%l]
  br i1 %g, label %body3, label %body4
body3:
  call hotspotcc void @java_method() ["deopt"(i64 %k)]
  br label %l
body4:
  call hotspotcc void @java_method() ["deopt"(i64 %k)]
  br label %l
l:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %k) ]
  %kn = add i64 %k, 1
  %c3 = icmp slt i64 %kn, %m
  br i1 %c3, label %h4, label %y
y:
  ret void
}

; The uncovered loop has a second backedge that a short nested loop covers
; with its only poll. That poll stays as well.
define void @nested_poll_kept(ptr %a, i32 %n, i1 %g) "java-method" {
; CHECK-LABEL: define void @nested_poll_kept(
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %j) ]
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; BUDGET-LABEL: define void @nested_poll_kept(
; BUDGET: call hotspotcc void @jeandle.safepoint_poll
entry:
  br label %uh
uh:                                  ; no poll on the backedge through ua
  %i = phi i32 [0,%entry],[%in,%ua],[%is,%slexit]
  br i1 %g, label %ua, label %sph
ua:
  %in = add i32 %i, 1
  %ca = icmp slt i32 %in, %n
  br i1 %ca, label %uh, label %ph5
sph:
  br label %sh
sh:                                  ; short: within the poll budget
  %j = phi i32 [0,%sph],[%jn,%sh]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %j) ]
  %jn = add i32 %j, 1
  %cs = icmp slt i32 %jn, 10
  br i1 %cs, label %sh, label %slexit
slexit:
  %is = add i32 %i, 1
  br label %uh
ph5:
  br label %h5
h5:                                  ; a call on every path
  %k = phi i64 [0,%ph5],[%kn,%l]
  br i1 %g, label %body5, label %body6
body5:
  call hotspotcc void @java_method() ["deopt"(i64 %k)]
  br label %l
body6:
  call hotspotcc void @java_method() ["deopt"(i64 %k)]
  br label %l
l:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 %k) ]
  %kn = add i64 %k, 1
  %c3 = icmp slt i64 %kn, 10
  br i1 %c3, label %h5, label %z
z:
  ret void
}

!java-method-compilation = !{}
