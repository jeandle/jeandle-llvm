; RUN: opt -passes=jeandle-oop-comparisons -verify-each -S %s | FileCheck %s --check-prefixes=COMMON,ZERO
; RUN: sed 's/^!java-method-compilation = !{!1}/!java-method-compilation = !{!2}/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefixes=COMMON,BASE

; Equality comparisons read the narrow references. A decode disappears with
; its comparison, or moves to the block that the comparison proved non-null.
; A decode that other wide uses keep in place brings no saving: its
; comparison is only rewritten when the other operand's decode goes away.
; A decode without a heap base register is a single shift: moving it to the
; non-null block pays only when the null successor is the likely path.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare void @observe(ptr addrspace(1))
declare void @poll()
declare i32 @personality(...)
declare void @llvm.experimental.deoptimize.isVoid(...)
declare i32 @llvm.experimental.deoptimize.i32(...)
declare i1 @llvm.experimental.deoptimize.i1(...)

define i1 @empty(ptr addrspace(1) %slot) #0 {
; COMMON-LABEL: @empty(
; COMMON: %n = load atomic
; COMMON-NEXT: %test = icmp eq ptr addrspace(3) null, %n
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) null, %w
  ret i1 %test
}

define i1 @encoded(ptr addrspace(1) %w) #0 {
; COMMON-LABEL: @encoded(
; COMMON-NEXT: %test = icmp ne ptr addrspace(1) %w, null
  %n = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  %test = icmp ne ptr addrspace(3) %n, null
  ret i1 %test
}

; Only the second decode goes away. The first is also a call argument.
define i1 @same(ptr addrspace(1) %a, ptr addrspace(1) %b) #0 {
; COMMON-LABEL: @same(
; COMMON: %n = load atomic
; COMMON-NEXT: %w = addrspacecast
; COMMON-NEXT: %m = load atomic
; COMMON-NEXT: %test = icmp ne ptr addrspace(3) %n, %m
; COMMON-NEXT: call void @observe(ptr addrspace(1) %w)
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %a acquire, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %m = load atomic ptr addrspace(3), ptr addrspace(1) %b seq_cst, align 4
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, %x
  call void @observe(ptr addrspace(1) %w)
  ret i1 %test
}

; The dereference lies in the non-null successor, which the profile takes
; for the rare path: the decode moves there.
define i32 @conditional(ptr addrspace(1) %slot) #0 {
; COMMON-LABEL: @conditional(
; COMMON: %n = load atomic
; COMMON-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; COMMON-NEXT: br i1 %test, label %read, label %zero, !prof !{{[0-9]+}}
; COMMON: read:
; COMMON-NEXT: %w = addrspacecast
; COMMON-NEXT: %field = getelementptr i8, ptr addrspace(1) %w, i64 16
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %zero, !prof !7
read:
  %field = getelementptr i8, ptr addrspace(1) %w, i64 16
  %value = load i32, ptr addrspace(1) %field
  ret i32 %value
zero:
  ret i32 9
}

; Without a profile the non-null successor may be the common path. A shift
; saved there is worth as much as one saved on the null path, so the decode
; stays in front of both.
define i32 @conditional_unprofiled(ptr addrspace(1) %slot) #0 {
; ZERO-LABEL: @conditional_unprofiled(
; ZERO-NEXT: %n = load atomic
; ZERO-NEXT: %w = addrspacecast
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %zero
; ZERO: read:
; ZERO-NEXT: %field = getelementptr i8, ptr addrspace(1) %w, i64 16
; BASE-LABEL: @conditional_unprofiled(
; BASE-NEXT: %n = load atomic
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %zero
; BASE: read:
; BASE-NEXT: %w = addrspacecast
; BASE-NEXT: %field = getelementptr i8, ptr addrspace(1) %w, i64 16
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %zero
read:
  %field = getelementptr i8, ptr addrspace(1) %w, i64 16
  %value = load i32, ptr addrspace(1) %field
  ret i32 %value
zero:
  ret i32 9
}

; The comparison also feeds a value use. Its decode stays for the frame state
; of the deopt block, which the non-null successor does not reach.
define void @shared_guard(ptr addrspace(3) %n, ptr %flag) #0 {
; COMMON-LABEL: @shared_guard(
; COMMON: %w = addrspacecast
; COMMON-NEXT: %test = icmp eq ptr addrspace(1) %w, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  store i1 %test, ptr %flag
  br i1 %test, label %fail, label %ok
fail:
  call void (...) @llvm.experimental.deoptimize.isVoid() #1 [ "deopt"(ptr addrspace(1) %w) ]
  ret void
ok:
  ret void
}

define i1 @derived(ptr addrspace(1) %base) #0 {
; COMMON-LABEL: @derived(
; COMMON: addrspacecast ptr addrspace(1) %field
; COMMON-NEXT: %test = icmp eq ptr addrspace(3) %n, null
  %field = getelementptr i8, ptr addrspace(1) %base, i64 12
  %n = addrspacecast ptr addrspace(1) %field to ptr addrspace(3)
  %test = icmp eq ptr addrspace(3) %n, null
  ret i1 %test
}

; The integer sum is a value use, even when many operations consume it.
define i32 @count(ptr addrspace(3) %n, i32 %x) #0 {
; COMMON-LABEL: @count(
; COMMON-NEXT: %test = icmp eq ptr addrspace(3) %n, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  %sum0 = zext i1 %test to i32
  %sum1 = add i32 %sum0, %x
  %sum2 = add i32 %sum1, %x
  %sum3 = add i32 %sum2, %x
  %sum4 = add i32 %sum3, %x
  %sum5 = add i32 %sum4, %x
  %sum6 = add i32 %sum5, %x
  %sum7 = add i32 %sum6, %x
  %sum8 = add i32 %sum7, %x
  ret i32 %sum8
}

; Speculation can share a deopt block with an implicit null guard. Here it is
; the non-null edge of the tested field that deoptimizes.
define void @nonnull_trap(ptr addrspace(3) %n) #0 {
; COMMON-LABEL: @nonnull_trap(
; COMMON-NEXT: %test = icmp eq ptr addrspace(3) %n, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %ok, label %fail
ok:
  ret void
fail:
  call void (...) @llvm.experimental.deoptimize.isVoid() #1 [ "deopt"() ]
  ret void
}

; A null guard keeps the register that the load can use as a faulting
; address with a zero heap base. With a heap base register the machine pass
; cannot use it, and the guard compares the narrow value.
define i32 @implicit_load(ptr addrspace(3) %n) #0 {
; COMMON-LABEL: @implicit_load(
; ZERO-NEXT: %w = addrspacecast
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !0
read:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; A monitor owner is a wide root even if the call is its last ordinary use.
define i1 @locked(ptr addrspace(3) %n, ptr addrspace(3) %m, ptr %lock) #0 {
; COMMON-LABEL: @locked(
; ZERO: call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %x, i64 196620, ptr addrspace(1) %w, ptr %lock) ]
; BASE: call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 16, ptr addrspace(3) %m, i64 196620, ptr addrspace(1) %w, ptr %lock) ]
; ZERO-NEXT: %same = icmp eq ptr addrspace(1) %x, %w
; BASE-NEXT: %same = icmp eq ptr addrspace(3) %m, %n
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %x, i64 196620, ptr addrspace(1) %w, ptr %lock) ]
  %same = icmp eq ptr addrspace(1) %x, %w
  ret i1 %same
}

define i1 @wide_at_later_call(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 {
; COMMON-LABEL: @wide_at_later_call(
; COMMON: call void @poll()
; COMMON-NEXT: call void @observe(ptr addrspace(1) %w)
; ZERO-NEXT: %same = icmp eq ptr addrspace(1) %w, %x
; BASE-NEXT: %same = icmp eq ptr addrspace(3) %n, %m
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  call void @poll()
  call void @observe(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
}

; The first operand is a call argument and stays decoded, for the argument
; and for the frame-state slot that it serves.
define i1 @invoke_local(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 personality ptr @personality {
; COMMON-LABEL: @invoke_local(
; COMMON: invoke void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w) ]
; ZERO: %same = icmp eq ptr addrspace(1) %w, %x
; BASE: %same = icmp eq ptr addrspace(3) %n, %m
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  invoke void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w) ]
    to label %normal unwind label %handler
normal:
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
handler:
  %lp = landingpad { ptr, i32 } cleanup
  resume { ptr, i32 } %lp
}

; The exceptional continuation needs the second operand wide. Neither decode
; goes away, so the comparison is not rewritten.
define i1 @unwind_use(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 personality ptr @personality {
; COMMON-LABEL: @unwind_use(
; COMMON: invoke void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w) ]
; COMMON: %same = icmp eq ptr addrspace(1) %w, %x
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  invoke void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w) ]
    to label %normal unwind label %handler
normal:
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
handler:
  %lp = landingpad { ptr, i32 } cleanup
  call void @observe(ptr addrspace(1) %x)
  resume { ptr, i32 } %lp
}

define i1 @side_stack_slot(ptr addrspace(3) %a, ptr addrspace(3) %b, i1 %ok) #0 personality ptr @personality {
; COMMON-LABEL: @side_stack_slot(
; COMMON: invoke void @poll() [ "deopt"(i64 0, i32 6, i32 6, i64 65552, ptr addrspace(3) %a) ]
; COMMON: %same = icmp eq ptr addrspace(3) %a, %b
; COMMON: @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65552, ptr addrspace(3) %a) ]
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  invoke void @poll() [ "deopt"(i64 0, i32 6, i32 6, i64 65548, ptr addrspace(1) %w) ]
    to label %check unwind label %handler
check:
  br i1 %ok, label %normal, label %fail
normal:
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
fail:
  %d = call i1 (...) @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65548, ptr addrspace(1) %w) ]
  ret i1 %d
handler:
  %lp = landingpad { ptr, i32 } cleanup
  resume { ptr, i32 } %lp
}

define i1 @side_monitor(ptr addrspace(3) %a, ptr addrspace(3) %b, i1 %ok, ptr %lock) #0 {
; COMMON-LABEL: @side_monitor(
; COMMON: call void @poll() [ "deopt"(i64 0, i32 6, i32 6, i64 65548, ptr addrspace(1) %w) ]
; ZERO: %same = icmp eq ptr addrspace(1) %w, %x
; BASE: %same = icmp eq ptr addrspace(3) %a, %b
; COMMON: @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 196620, ptr addrspace(1) %w, ptr %lock) ]
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  call void @poll() [ "deopt"(i64 0, i32 6, i32 6, i64 65548, ptr addrspace(1) %w) ]
  br i1 %ok, label %normal, label %fail
normal:
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
fail:
  %d = call i1 (...) @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 196620, ptr addrspace(1) %w, ptr %lock) ]
  ret i1 %d
}

; A deopt block on another branch reports the compared reference. The slot
; takes the narrow value, which is all the decode was needed for.
define i1 @side_before_poll(ptr addrspace(3) %a, ptr addrspace(3) %b, i1 %ok) #0 {
; COMMON-LABEL: @side_before_poll(
; COMMON: %same = icmp eq ptr addrspace(3) %a, %b
; COMMON: @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65552, ptr addrspace(3) %a) ]
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  br i1 %ok, label %normal, label %fail
normal:
  call void @poll()
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
fail:
  %d = call i1 (...) @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65548, ptr addrspace(1) %w) ]
  ret i1 %d
}

define i1 @loop_detour(ptr addrspace(3) %a, ptr addrspace(3) %b, i1 %ok, i1 %more) #0 {
; COMMON-LABEL: @loop_detour(
; COMMON: %same = icmp eq ptr addrspace(3) %a, %b
; COMMON: @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65552, ptr addrspace(3) %a) ]
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  call void @poll()
  br i1 %ok, label %normal, label %loop
normal:
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
loop:
  call void @poll()
  br i1 %more, label %loop, label %fail
fail:
  %d = call i1 (...) @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65548, ptr addrspace(1) %w) ]
  ret i1 %d
}

; With a zero heap base, saving a decode is not worth keeping a second
; representation of %w alive across the first call.
define i1 @wide_after_call(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 {
; COMMON-LABEL: @wide_after_call(
; COMMON: call void @observe(ptr addrspace(1) %w)
; ZERO-NEXT: %same = icmp eq ptr addrspace(1) %w, %x
; BASE-NEXT: %same = icmp eq ptr addrspace(3) %n, %m
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  call void @observe(ptr addrspace(1) %w)
  ret i1 %same
}

; Both operands are call arguments. Neither decode goes away and the
; comparison keeps the wide values that are live for the call anyway.
define i1 @same_across_call(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 {
; COMMON-LABEL: @same_across_call(
; COMMON: %w = addrspacecast
; COMMON-NEXT: %x = addrspacecast
; COMMON-NEXT: call void @observe(ptr addrspace(1) %w, ptr addrspace(1) %x) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w, i64 16, ptr addrspace(1) %x) ]
; COMMON-NEXT: %same = icmp eq ptr addrspace(1) %w, %x
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w, ptr addrspace(1) %x) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w, i64 16, ptr addrspace(1) %x) ]
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
}

; The call has an argument before the bundle. The first reference is only
; compared: its slot takes the narrow value, and the scope header and the
; second slot stay as they are.
declare i32 @callee(ptr addrspace(1), i32)
define i1 @args_and_slots(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 {
; COMMON-LABEL: @args_and_slots(
; COMMON-NEXT: %v = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
; COMMON-NEXT: %r = call i32 @callee(ptr addrspace(1) %v, i32 5) [ "deopt"(i64 0, i32 7, i32 7, i64 16, ptr addrspace(3) %n, i64 4294967308, ptr addrspace(1) %v) ]
; COMMON-NEXT: %empty = icmp eq ptr addrspace(3) %n, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %v = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  %r = call i32 @callee(ptr addrspace(1) %v, i32 5) [ "deopt"(i64 0, i32 7, i32 7, i64 12, ptr addrspace(1) %w, i64 4294967308, ptr addrspace(1) %v) ]
  %empty = icmp eq ptr addrspace(1) %w, null
  ret i1 %empty
}

; The decode moves behind the null test. The safepoint that follows it
; reports the moved decode, which the load after the call keeps live.
define i32 @moved_slot_live(ptr addrspace(3) %n) #0 {
; COMMON-LABEL: @moved_slot_live(
; COMMON-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; COMMON-NEXT: br i1 %test, label %read, label %zero, !prof !{{[0-9]+}}
; COMMON: read:
; COMMON-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; COMMON-NEXT: call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
; COMMON-NEXT: %v = load i32, ptr addrspace(1) %w
; COMMON-NOT: addrspace(1) %w, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %zero, !prof !7
read:
  call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
zero:
  ret i32 0
}

; Nothing needs the wide value behind the test: the decode goes away and
; the slot reports the narrow reference.
define void @moved_slot_narrow(ptr addrspace(3) %n) #0 {
; COMMON-LABEL: @moved_slot_narrow(
; COMMON-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; COMMON-NEXT: br i1 %test, label %read, label %zero, !prof !{{[0-9]+}}
; COMMON: read:
; COMMON-NEXT: call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 16, ptr addrspace(3) %n) ]
; COMMON-NEXT: ret void
; COMMON-NOT: addrspacecast
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %zero, !prof !7
read:
  call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
  ret void
zero:
  ret void
}

; An encode of a decode is the narrow value. The decode of the stored
; reference is only tested.
define i1 @encode_of_decode(ptr addrspace(1) %p) #0 {
; COMMON-LABEL: @encode_of_decode(
; COMMON-NEXT: %n = load atomic ptr addrspace(3)
; COMMON-NEXT: store atomic ptr addrspace(3) %n, ptr addrspace(1) %p unordered, align 4
; COMMON-NEXT: %t = icmp eq ptr addrspace(3) %n, null
; COMMON-NOT: addrspacecast
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %e = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  store atomic ptr addrspace(3) %e, ptr addrspace(1) %p unordered, align 4
  %t = icmp eq ptr addrspace(1) %w, null
  ret i1 %t
}

; The test of the encoded reference reads the wide value while the decode
; is still there. The test of the decoded reference takes the decode away,
; and the first one reads the narrow value as well.
define i1 @encode_then_decode(ptr addrspace(1) %p) #0 {
; COMMON-LABEL: @encode_then_decode(
; COMMON-NEXT: %n = load atomic ptr addrspace(3)
; COMMON-NEXT: %t1 = icmp eq ptr addrspace(3) %n, null
; COMMON-NEXT: %t2 = icmp eq ptr addrspace(3) %n, null
; COMMON-NEXT: %a = and i1 %t1, %t2
; COMMON-NOT: addrspacecast
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %e = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  %t1 = icmp eq ptr addrspace(3) %e, null
  %t2 = icmp eq ptr addrspace(1) %w, null
  %a = and i1 %t1, %t2
  ret i1 %a
}

; A value use of the comparison needs no wide operand.
define i32 @select_use(ptr addrspace(3) %n) #0 {
; COMMON-LABEL: @select_use(
; COMMON-NEXT: %test = icmp eq ptr addrspace(3) %n, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  %chosen = select i1 %test, i32 1, i32 2
  ret i32 %chosen
}

; Reference inequality leaves the invariant reference nullable. Moving its
; decode into the loop repeats the work, even with a heap base register.
define void @invariant_reference(ptr addrspace(3) %n, ptr addrspace(1) %p) #0 {
; COMMON-LABEL: @invariant_reference(
; COMMON: entry:
; COMMON-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; COMMON: loop:
; COMMON: %different = icmp ne ptr addrspace(1) %w, %other
; COMMON: body:
; COMMON-NEXT: call void @observe(ptr addrspace(1) %w)
entry:
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  br label %loop
loop:
  %m = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
  %other = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %other)
  %different = icmp ne ptr addrspace(1) %w, %other
  br i1 %different, label %body, label %exit, !prof !7
body:
  call void @observe(ptr addrspace(1) %w)
  br label %loop
exit:
  ret void
}

; A comparison that retires its other operand can leave a shared decode
; with just one comparison. That last comparison can then sink the decode.
define void @last_comparison(ptr addrspace(3) %n, ptr addrspace(3) %m, ptr %p) #0 {
; COMMON-LABEL: @last_comparison(
; COMMON-NEXT: %same = icmp eq ptr addrspace(3) %n, %m
; COMMON: %live = icmp ne ptr addrspace(3) %n, null
; COMMON: body:
; COMMON-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; COMMON-NEXT: call void @observe(ptr addrspace(1) %w)
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %other = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  %same = icmp eq ptr addrspace(1) %w, %other
  store i1 %same, ptr %p
  %live = icmp ne ptr addrspace(1) %w, null
  br i1 %live, label %body, label %exit, !prof !7
body:
  call void @observe(ptr addrspace(1) %w)
  br label %exit
exit:
  ret void
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
attributes #1 = { "jeandle-implicit-null-check" }
; A record without the heap-base flag, and one with a heap base register.
!java-method-compilation = !{!1}
!0 = !{}
!1 = !{i1 true}
!2 = !{i1 true, i1 false}
!7 = !{!"branch_weights", i32 1, i32 9}

; A phi reads its input on the outgoing edge of the invoke, even when the
; invoke is also the last ordinary instruction of the decode block.
define ptr addrspace(1) @phi_on_invoke(ptr addrspace(3) %n) #0 personality ptr @personality {
; COMMON-LABEL: @phi_on_invoke(
; COMMON: invoke void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
; COMMON: %p = phi ptr addrspace(1) [ %w, %read ], [ null, %entry ]
entry:
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %join, !prof !7
read:
  invoke void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
      to label %join unwind label %unwind
join:
  %p = phi ptr addrspace(1) [ %w, %read ], [ null, %entry ]
  ret ptr addrspace(1) %p
unwind:
  %ex = landingpad { ptr, i32 } cleanup
  resume { ptr, i32 } %ex
}

; Re-entering the block that defines the decode begins a new lifetime.
; An ordinary argument of the last call is not a use after that call.
define void @new_decode_on_backedge(ptr addrspace(1) %slot, i1 %more) #0 {
; COMMON-LABEL: @new_decode_on_backedge(
; COMMON: %w = addrspacecast
; COMMON: call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
; ZERO: call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 4, i32 4, i64 16, ptr addrspace(3) %n) ]
; BASE: call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 4, i32 4, i64 12, ptr addrspace(1) %w) ]
  br label %head
head:
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %exit, !prof !7
read:
  call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
  br label %latch
latch:
  call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 4, i32 4, i64 12, ptr addrspace(1) %w) ]
  br i1 %more, label %head, label %exit
exit:
  ret void
}
