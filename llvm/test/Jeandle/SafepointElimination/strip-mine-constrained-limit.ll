; RUN: opt -passes='loop-simplify,lcssa,safepoint-strip-mining' -verify-each -S %s | FileCheck %s --check-prefix=COUNTED
; RUN: opt -passes='loop-simplify,lcssa,safepoint-strip-mining<strip-mining>,safepoint-budget-strip-mining,verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -verify-each -S %s | FileCheck %s

declare hotspotcc void @jeandle.safepoint_poll()
declare i32 @llvm.umin.i32(i32, i32)

; IRCE constrains the main interval to min(length,count). Indvars then
; canonicalizes its exit to equality. At loop entry both operands exceed zero.
define i32 @constrained(ptr %a, i32 noundef %length, i32 noundef %count) "java-method" {
entry:
  %enter = icmp sgt i32 %count, 0
  br i1 %enter, label %check, label %empty
check:
  %limit = call i32 @llvm.umin.i32(i32 %length, i32 %count)
  %zero = icmp eq i32 %length, 0
  br i1 %zero, label %empty, label %preheader
preheader:
  br label %loop
loop:
  %iv = phi i32 [ 0, %preheader ], [ %next, %loop ]
  %sum = phi i32 [ 0, %preheader ], [ %acc, %loop ]
  %ptr = getelementptr i32, ptr %a, i32 %iv
  %value = load i32, ptr %ptr
  %acc = add i32 %sum, %value
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i32 %acc) ]
  %more = icmp ne i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %acc
empty:
  ret i32 0
}

; CHECK-LABEL: define i32 @constrained(
; CHECK: loop:
; CHECK: icmp ult i32 %next, %outer.inner.limit
; CHECK: br i1 %more, label %loop, label %loop.outer.latch
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
declare i64 @llvm.umin.i64(i64, i64)

; The truncation flag can produce poison, but a prior branch has already
; used the result and the wide end is noundef.
; CHECK-LABEL: @clamped_wide_end(
; CHECK: %more = icmp ult i32 %next, %outer.inner.limit
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
define i32 @clamped_wide_end(ptr %p, i32 noundef range(i32 0, -2147483648) %length, i64 noundef %end) "java-method" {
entry:
  %enter = icmp sgt i64 %end, 0
  br i1 %enter, label %bound, label %exit
bound:
  %min = call i64 @llvm.umin.i64(i64 %end, i64 4294967295)
  %narrow = trunc nuw i64 %min to i32
  %ok = icmp ule i32 %narrow, %length
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %loop ]
  %sum = phi i32 [ 0, %preheader ], [ %acc, %loop ]
  %addr = getelementptr i32, ptr %p, i32 %i
  %value = load i32, ptr %addr
  %acc = add i32 %sum, %value
  %next = add nuw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp ne i32 %next, %narrow
  br i1 %more, label %loop, label %out
out:
  ret i32 %acc
exit:
  ret i32 0
}

; The prefix cap becomes min((length-1)/3+1,end). The flags on the cap
; prevent ValueTracking from ruling out poison. A side exit can return before
; its first use in the source latch, so the first batch must be entered.
; CHECK-LABEL: @affine_prefix(
; CHECK: %exclusive.limit.fr = freeze i32 %limit
; CHECK: loop:
; CHECK: br i1 %stop, label %early, label %latch
; CHECK: latch:
; CHECK: %more = icmp ult i32 %next, %outer.inner.limit
; CHECK: loop.outer:
; CHECK-NOT: br i1
; CHECK: br label %loop.outer.inner.entry
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
define i32 @affine_prefix(ptr %p, i32 noundef range(i32 0, -2147483648) %length, i32 noundef %end, i1 %stop) "java-method" {
entry:
  %enter = icmp sgt i32 %end, 0
  br i1 %enter, label %bound, label %empty
bound:
  %pred = add nsw i32 %length, -1
  %q = udiv i32 %pred, 3
  %count = add nuw nsw i32 %q, 1
  %limit = call i32 @llvm.umin.i32(i32 %count, i32 %end)
  %nonzero = icmp ne i32 %length, 0
  br i1 %nonzero, label %pre, label %empty
pre:
  br label %loop
loop:
  %i = phi i32 [ 0, %pre ], [ %next, %latch ]
  %at = getelementptr i32, ptr %p, i32 %i
  %value = load volatile i32, ptr %at
  br i1 %stop, label %early, label %latch
latch:
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp ne i32 %next, %limit
  br i1 %more, label %loop, label %out
early:
  ret i32 %value
out:
  ret i32 1
empty:
  ret i32 0
}

; On odd inputs exact shift produces poison, yet the original early return
; still performs the first load. SCEV knows the limit is positive when defined.
; CHECK-LABEL: @poison_before_latch(
; CHECK: freeze i32 %limit
; CHECK: loop:
; CHECK: load volatile i32
; CHECK: br i1 %stop, label %early, label %latch
; CHECK: loop.outer:
; CHECK-NOT: br i1
; CHECK: br label %loop.outer.inner.entry
define i32 @poison_before_latch(ptr %p, i32 noundef %n, i1 %stop) "java-method" {
entry:
  %x = lshr exact i32 %n, 1
  %limited = and i32 %x, 2147483646
  %limit = or i32 %limited, 1
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %addr = getelementptr i32, ptr %p, i32 %i
  %value = load volatile i32, ptr %addr
  br i1 %stop, label %early, label %latch
latch:
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp ne i32 %next, %limit
  br i1 %more, label %loop, label %out
early:
  ret i32 %value
out:
  ret i32 1
}

; Repeated uses of an undef-dependent even bound need not agree. If its
; entry test succeeds and the loop is entered, the source always executes
; the first iteration; its equality latch cannot terminate on an odd IV.
; COUNTED-LABEL: @unstable_even_limit(
; COUNTED-NOT: .outer
; COUNTED: %more = icmp ne i32 %next, %limit
define i32 @unstable_even_limit(i32 %input, ptr %p, i1 %stop) "java-method" {
entry:
  %limit = and i32 %input, 2147483646
  %positive = icmp ugt i32 %limit, 0
  br i1 %positive, label %pre, label %empty
pre:
  br label %loop
loop:
  %i = phi i32 [ 0, %pre ], [ %next, %latch ]
  store volatile i32 %i, ptr %p
  br i1 %stop, label %early, label %latch
latch:
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp ne i32 %next, %limit
  br i1 %more, label %loop, label %out
early:
  ret i32 1
out:
  ret i32 %next
empty:
  ret i32 0
}

!java-method-compilation = !{}
