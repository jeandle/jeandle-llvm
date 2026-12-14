; RUN: opt -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=480 -S %s | FileCheck %s --check-prefix=SHORT
; RUN: opt -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=479 -S %s | FileCheck %s --check-prefix=LONG
; SHORT-LABEL: define i32 @boundedNest(
; SHORT-NOT: call hotspotcc void @jeandle.safepoint_poll
; SHORT: done:
; SHORT: call hotspotcc void @jeandle.safepoint_poll
; LONG: outer.end:
; LONG: call hotspotcc void @jeandle.safepoint_poll

; Fifteen outer iterations can enter up to thirty-one inner iterations each.
declare hotspotcc void @jeandle.safepoint_poll()

define i32 @boundedNest(ptr %a, i32 %marg, i32 %narg) "java-method" {
entry:
  %m = and i32 %marg, 15
  %n = and i32 %narg, 31
  %enter = icmp ne i32 %m, 0
  br i1 %enter, label %outer, label %done
outer:
  %i = phi i32 [0, %entry], [%inext, %outer.end]
  %s = phi i32 [3, %entry], [%ss, %outer.end]
  %run = icmp ne i32 %n, 0
  br i1 %run, label %inner, label %outer.end
inner:
  %j = phi i32 [0, %outer], [%jnext, %inner]
  %v = phi i32 [%s, %outer], [%vnext, %inner]
  %ix = and i32 %v, 255
  %p = getelementptr i32, ptr %a, i32 %ix
  %u = load i32, ptr %p
  %vnext = add i32 %u, %i
  %jnext = add nuw nsw i32 %j, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %i, i32 %jnext, i32 %vnext) ]
  %stay = icmp ult i32 %jnext, %n
  br i1 %stay, label %inner, label %outer.end
outer.end:
  %ss = phi i32 [%s, %outer], [%vnext, %inner]
  %inext = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %inext, i32 %ss) ]
  %more = icmp ult i32 %inext, %m
  br i1 %more, label %outer, label %done
done:
  %result = phi i32 [3, %entry], [%ss, %outer.end]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %result) ]
  ret i32 %result
}

!java-method-compilation = !{}
