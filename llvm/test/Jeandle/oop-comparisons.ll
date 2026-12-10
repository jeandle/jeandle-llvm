; RUN: opt -passes=jeandle-oop-comparisons -verify-each -S %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare void @observe(ptr addrspace(1))
declare void @poll()
declare i32 @personality(...)
declare void @llvm.experimental.deoptimize.isVoid(...)
declare i1 @llvm.experimental.deoptimize.i1(...)

define i1 @empty(ptr addrspace(1) %slot) #0 {
; CHECK-LABEL: @empty(
; CHECK: %n = load atomic
; CHECK-NEXT: %test = icmp eq ptr addrspace(3) %n, null
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) null, %w
  ret i1 %test
}

define i1 @encoded(ptr addrspace(1) %w) #0 {
; CHECK-LABEL: @encoded(
; CHECK-NEXT: %test = icmp ne ptr addrspace(1) %w, null
  %n = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  %test = icmp ne ptr addrspace(3) %n, null
  ret i1 %test
}

define i1 @same(ptr addrspace(1) %a, ptr addrspace(1) %b) #0 {
; CHECK-LABEL: @same(
; CHECK: %n = load atomic
; CHECK-NEXT: %w = addrspacecast
; CHECK-NEXT: %m = load atomic
; CHECK-NEXT: %test = icmp ne ptr addrspace(3) %n, %m
; CHECK-NEXT: call void @observe(ptr addrspace(1) %w)
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %a acquire, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %m = load atomic ptr addrspace(3), ptr addrspace(1) %b seq_cst, align 4
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, %x
  call void @observe(ptr addrspace(1) %w)
  ret i1 %test
}

define i32 @conditional(ptr addrspace(1) %slot) #0 {
; CHECK-LABEL: @conditional(
; CHECK: %n = load atomic
; CHECK-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; CHECK-NEXT: br i1 %test, label %read, label %zero
; CHECK: read:
; CHECK-NEXT: %w = addrspacecast
; CHECK-NEXT: %field = getelementptr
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

define void @shared_guard(ptr addrspace(3) %n, ptr %flag) #0 {
; CHECK-LABEL: @shared_guard(
; CHECK: %w = addrspacecast
; CHECK-NEXT: %test = icmp eq ptr addrspace(1) %w, null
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
; CHECK-LABEL: @derived(
; CHECK: addrspacecast ptr addrspace(1) %field
; CHECK-NEXT: %test = icmp eq ptr addrspace(3) %n, null
  %field = getelementptr i8, ptr addrspace(1) %base, i64 12
  %n = addrspacecast ptr addrspace(1) %field to ptr addrspace(3)
  %test = icmp eq ptr addrspace(3) %n, null
  ret i1 %test
}

; The integer sum is a value use, even when many operations consume it.
define i32 @count(ptr addrspace(3) %n, i32 %x) #0 {
; CHECK-LABEL: @count(
; CHECK-NEXT: %test = icmp eq ptr addrspace(3) %n, null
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
  %sum9 = add i32 %sum8, %x
  %sum10 = add i32 %sum9, %x
  %sum11 = add i32 %sum10, %x
  %sum12 = add i32 %sum11, %x
  %sum13 = add i32 %sum12, %x
  %sum14 = add i32 %sum13, %x
  %sum15 = add i32 %sum14, %x
  %sum16 = add i32 %sum15, %x
  %sum17 = add i32 %sum16, %x
  %sum18 = add i32 %sum17, %x
  %sum19 = add i32 %sum18, %x
  %sum20 = add i32 %sum19, %x
  %sum21 = add i32 %sum20, %x
  %sum22 = add i32 %sum21, %x
  %sum23 = add i32 %sum22, %x
  %sum24 = add i32 %sum23, %x
  ret i32 %sum24
}

; Speculation can share a deopt block with an implicit null guard. Here it is
; the non-null edge of the tested field that deoptimizes.
define void @nonnull_trap(ptr addrspace(3) %n) #0 {
; CHECK-LABEL: @nonnull_trap(
; CHECK-NEXT: %test = icmp eq ptr addrspace(3) %n, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %ok, label %fail
ok:
  ret void
fail:
  call void (...) @llvm.experimental.deoptimize.isVoid() #1 [ "deopt"() ]
  ret void
}

; Keep the register that the load can use as a faulting address.
define i32 @implicit_load(ptr addrspace(3) %n) #0 {
; CHECK-LABEL: @implicit_load(
; CHECK-NEXT: %w = addrspacecast
; CHECK-NEXT: %test = icmp ne ptr addrspace(1) %w, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !0
read:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; A monitor owner must remain wide. Its comparison also retains the other
; operand's local slot, even after discovering that the local could be narrow.
define i1 @locked(ptr addrspace(3) %n, ptr addrspace(3) %m, ptr %lock) #0 {
; CHECK-LABEL: @locked(
; CHECK: call void @observe(ptr addrspace(1) %w) [ "deopt"({{.*}}i64 12, ptr addrspace(1) %x, i64 196620, ptr addrspace(1) %w
; CHECK-NEXT: %same = icmp eq ptr addrspace(1) %x, %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %x, i64 196620, ptr addrspace(1) %w, ptr %lock) ]
  %same = icmp eq ptr addrspace(1) %x, %w
  ret i1 %same
}

define i1 @wide_at_later_call(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 {
; CHECK-LABEL: @wide_at_later_call(
; CHECK: call void @poll()
; CHECK-NEXT: call void @observe(ptr addrspace(1) %w)
; CHECK-NEXT: %same = icmp eq ptr addrspace(1) %w, %x
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  call void @poll()
  call void @observe(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
}

define i1 @invoke_local(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 personality ptr @personality {
; CHECK-LABEL: @invoke_local(
; CHECK: invoke void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 16, ptr addrspace(3) %n) ]
; CHECK: %same = icmp eq ptr addrspace(3) %n, %m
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

; The exceptional continuation needs the second operand wide. The local for
; the first operand and the comparison must retain their original types.
define i1 @unwind_use(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 personality ptr @personality {
; CHECK-LABEL: @unwind_use(
; CHECK: invoke void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w) ]
; CHECK: %same = icmp eq ptr addrspace(1) %w, %x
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
; CHECK-LABEL: @side_stack_slot(
; CHECK: invoke void @poll() [ "deopt"(i64 0, i32 6, i32 6, i64 65552, ptr addrspace(3) %a) ]
; CHECK: %same = icmp eq ptr addrspace(3) %a, %b
; CHECK: @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65552, ptr addrspace(3) %a) ]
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
; CHECK-LABEL: @side_monitor(
; CHECK: call void @poll() [ "deopt"(i64 0, i32 6, i32 6, i64 65548, ptr addrspace(1) %w) ]
; CHECK: %same = icmp eq ptr addrspace(1) %w, %x
; CHECK: @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 196620, ptr addrspace(1) %w, ptr %lock) ]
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

define i1 @side_before_poll(ptr addrspace(3) %a, ptr addrspace(3) %b, i1 %ok) #0 {
; CHECK-LABEL: @side_before_poll(
; CHECK: %same = icmp eq ptr addrspace(1) %w, %x
; CHECK: @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65548, ptr addrspace(1) %w) ]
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
; CHECK-LABEL: @loop_detour(
; CHECK: %same = icmp eq ptr addrspace(1) %w, %x
; CHECK: @llvm.experimental.deoptimize.i1() [ "deopt"(i64 1, i32 9, i32 9, i64 65548, ptr addrspace(1) %w) ]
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

define i1 @wide_after_call(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 {
; CHECK-LABEL: @wide_after_call(
; CHECK: call void @observe(ptr addrspace(1) %w)
; CHECK-NEXT: %same = icmp eq ptr addrspace(1) %w, %x
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  call void @observe(ptr addrspace(1) %w)
  ret i1 %same
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
attributes #1 = { "jeandle-implicit-null-check" }
!java-method-compilation = !{}
!0 = !{}
