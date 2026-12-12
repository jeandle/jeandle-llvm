; RUN: opt -passes='jeandle-check-optimization' -verify-each -S %s | FileCheck %s --check-prefix=PIPE
; RUN: opt -jeandle-optimize-checks=false -passes='jeandle-check-optimization' -verify-each -S %s | FileCheck %s --check-prefix=NOOPT
; RUN: opt -passes='loop-simplify,lcssa,jeandle-invariant-type-checks' -verify-each -S %s | FileCheck %s --check-prefixes=DIRECT,NEG
;
; The main loop is the shape exposed by IRCE from a real aastore loop:
; entry guards exclude zero iterations and the array is known nonnull there.
; The predicate's metadata-cache effects are retained on the moved call.

declare i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1)) nounwind "gc-leaf-function"
declare void @opaque(ptr addrspace(1)) nounwind
declare void @may_throw() willreturn
declare void @may_not_return() nounwind
declare void @llvm.assume(i1)
declare void @llvm.experimental.guard(i1, ...)
declare void @llvm.experimental.deoptimize.isVoid(...)

define void @invariant_main(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 noundef %n) {
; NOOPT-LABEL: define void @invariant_main(
; NOOPT: loop:
; NOOPT: %ok = call i1 @jeandle.array_store_check
; PIPE-LABEL: define void @invariant_main(
; PIPE: preheader:
; PIPE-NEXT: %ok = call i1 @jeandle.array_store_check
; PIPE: loop
; PIPE-NOT: call i1 @jeandle.array_store_check
; PIPE: ret void
; DIRECT-LABEL: define void @invariant_main(
; DIRECT: preheader:
; DIRECT-NEXT: %ok = call i1 @jeandle.array_store_check
; DIRECT: br i1 %ok
; DIRECT: loop.us:
; DIRECT-NOT: call i1 @jeandle.array_store_check
; DIRECT: store ptr addrspace(1)
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %store]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %store, label %fail
store:
  %p = getelementptr ptr addrspace(1), ptr addrspace(1) %array, i32 %i
  store ptr addrspace(1) %value, ptr addrspace(1) %p
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  call void (...) @llvm.experimental.deoptimize.isVoid() [ "deopt"(ptr addrspace(1) %array, i32 %i) ]
  ret void
exit:
  ret void
}

; A proven bounds fact may precede the predicate in the main-loop header.
define void @invariant_assume_prefix(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 noundef %n) {
; DIRECT-LABEL: define void @invariant_assume_prefix(
; DIRECT: preheader:
; DIRECT-NEXT: %ok = call i1 @jeandle.array_store_check
; DIRECT-NEXT: br i1 %ok
; DIRECT: loop.us:
; DIRECT-NOT: call i1 @jeandle.array_store_check
; DIRECT: store ptr addrspace(1)
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %store]
  %in_bounds = icmp ult i32 %i, %n
  call void @llvm.assume(i1 %in_bounds)
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %store, label %fail
store:
  %p = getelementptr ptr addrspace(1), ptr addrspace(1) %array, i32 %i
  store ptr addrspace(1) %value, ptr addrspace(1) %p
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  call void (...) @llvm.experimental.deoptimize.isVoid() [ "deopt"(ptr addrspace(1) %array, i32 %i) ]
  ret void
exit:
  ret void
}

; No entry fact may be taken from the original call's argument contracts.
define i32 @nullable_array(ptr addrspace(1) noundef %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @nullable_array(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; No entry fact may be taken from the original call's argument contracts.
define i32 @undefined_array(ptr addrspace(1) nonnull %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @undefined_array(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; No entry fact may be taken from the original call's argument contracts.
define i32 @undefined_value(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) %value, i32 %n) {
; NEG-LABEL: define i32 @undefined_value(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; No entry fact may be taken from the original call's argument contracts.
define i32 @changing_value(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, ptr addrspace(1) noundef %other, i32 %n) {
; NEG-LABEL: define i32 @changing_value(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %v = phi ptr addrspace(1) [%value, %entry], [%other, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; No entry fact may be taken from the original call's argument contracts.
define i32 @changing_receiver(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, ptr addrspace(1) noundef nonnull %other, i32 %n) {
; NEG-LABEL: define i32 @changing_receiver(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %a = phi ptr addrspace(1) [%array, %entry], [%other, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %a)
  br i1 %ok, label %latch, label %fail
latch:
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; No entry fact may be taken from the original call's argument contracts.
define i32 @fresh_receiver(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, ptr %slot, i32 %n) {
; NEG-LABEL: define i32 @fresh_receiver(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %a = load ptr addrspace(1), ptr %slot, !nonnull !0, !noundef !0
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %a)
  br i1 %ok, label %latch, label %fail
latch:
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; No entry fact may be taken from the original call's argument contracts.
define i32 @deopt_bundle(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @deopt_bundle(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array) [ "deopt"(ptr addrspace(1) %array) ]
  br i1 %ok, label %latch, label %fail
latch:
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; No entry fact may be taken from the original call's argument contracts.
define i32 @unknown_bundle(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @unknown_bundle(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array) [ "custom"(ptr addrspace(1) %array) ]
  br i1 %ok, label %latch, label %fail
latch:
  call void @opaque(ptr addrspace(1) %array)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; A conditional aastore must not populate metadata caches on the unused path.
define i32 @conditional_use(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n, i1 %use) {
; NEG-LABEL: define i32 @conditional_use(
; NEG: check:
; NEG-NEXT: %ok = call i1 @jeandle.array_store_check
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  br i1 %use, label %check, label %latch
check:
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; A preceding ordinary call can exit before the predicate is evaluated.
define i32 @effect_before_use(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @effect_before_use(
; NEG: loop:
; NEG: call void @may_throw()
; NEG-NEXT: %ok = call i1 @jeandle.array_store_check
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  call void @may_throw()
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; A nonthrowing call may still fail to return before the predicate.
define i32 @nonreturn_before_use(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @nonreturn_before_use(
; NEG: loop:
; NEG: call void @may_not_return()
; NEG-NEXT: %ok = call i1 @jeandle.array_store_check
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  call void @may_not_return()
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

; A deoptimizing guard can leave the loop before the predicate.
define i32 @deopt_before_use(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n, i1 %condition) {
; NEG-LABEL: define i32 @deopt_before_use(
; NEG: loop:
; NEG: call void (i1, ...) @llvm.experimental.guard
; NEG-NEXT: %ok = call i1 @jeandle.array_store_check
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  call void (i1, ...) @llvm.experimental.guard(i1 %condition) [ "deopt"(ptr addrspace(1) %array, i32 %i) ]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}


define i32 @convergent_predicate(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @convergent_predicate(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array) convergent
  br i1 %ok, label %latch, label %fail
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

define i32 @noduplicate_predicate(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @noduplicate_predicate(
; NEG: loop:
; NEG: %ok = call i1 @jeandle.array_store_check
; NEG: br i1 %ok
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array) noduplicate
  br i1 %ok, label %latch, label %fail
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

declare i32 @__gxx_personality_v0(...)

define i32 @invoke_predicate(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n) personality ptr @__gxx_personality_v0 {
; NEG-LABEL: define i32 @invoke_predicate(
; NEG: loop:
; NEG: %ok = invoke i1 @jeandle.array_store_check
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %ok = invoke i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
          to label %checked unwind label %exception
checked:
  br i1 %ok, label %latch, label %fail
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exception:
  %landing = landingpad {ptr, i32} cleanup
  resume {ptr, i32} %landing
fail:
  ret i32 -1
exit:
  ret i32 %next
}

@effect = external global i32

define i32 @effect_before_check(ptr addrspace(1) noundef nonnull %array, ptr addrspace(1) noundef %value, i32 %n) {
; NEG-LABEL: define i32 @effect_before_check(
; NEG: loop:
; NEG: store volatile i32 %i, ptr @effect
; NEG-NEXT: %ok = call i1 @jeandle.array_store_check
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  store volatile i32 %i, ptr @effect
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  br i1 %ok, label %latch, label %fail
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  ret i32 -1
exit:
  ret i32 %next
}

!java-method-compilation = !{}
!0 = !{}
