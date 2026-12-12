; RUN: opt -passes=jeandle-oop-comparisons -verify-each -S %s | FileCheck %s --check-prefix=ZERO
; RUN: sed 's/^!0 = !{i1 true, i1 true}/!0 = !{i1 true, i1 false}/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefix=BASE
; RUN: sed 's/^!java-method-compilation = !{!0}/!java-method-compilation = !{!1}/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefix=ZERO

; A null guard keeps its wide comparison while the machine pass can still
; turn the access behind it into the faulting check and the decoded reference
; costs nothing that the narrow form saves: with a zero heap base it is one
; shift. With a heap base register the machine pass cannot fold an access
; through the heap base register, and the wide form pays the null-safe decode
; on every path: the guard then compares the narrow value, and the decode
; follows the test.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare void @poll()
declare i32 @use(ptr addrspace(1))
declare i32 @usei(i32)
declare i32 @llvm.experimental.deoptimize.i32(...)

define i32 @guard_load(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_load(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-LABEL: @guard_load(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; The access behind the guard is a store.
define void @guard_store(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_store(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %write, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: write:
; ZERO-NEXT: store i32 1, ptr addrspace(1) %w
; BASE-LABEL: @guard_store(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %write, label %fail, !make.implicit !{{[0-9]+}}
; BASE: write:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: store i32 1, ptr addrspace(1) %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %write, label %fail, !make.implicit !2
write:
  store i32 1, ptr addrspace(1) %w
  ret void
fail:
  ret void
}

; The frame state of the guard's null path names the decoded reference. The
; wide value does not reach that path: the slot takes the narrow one.
define i32 @guard_deopt(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_deopt(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: fail:
; ZERO-NEXT: call i32 (...) @llvm.experimental.deoptimize.i32() #{{[0-9]+}} [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
; BASE-LABEL: @guard_deopt(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE: fail:
; BASE-NEXT: call i32 (...) @llvm.experimental.deoptimize.i32() #{{[0-9]+}} [ "deopt"(i64 0, i32 5, i32 5, i64 16, ptr addrspace(3) %n) ]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32() #1 [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  ret i32 %d
}

; A loop that calls reads the decoded reference on every turn. With a heap
; base register the frame state of the call takes the wide value that the
; guard leaves behind: a narrow slot would be a second copy of the reference
; carried around the loop.
define i32 @guard_loop_read(ptr addrspace(3) %n, i32 %k) #0 {
; ZERO-LABEL: @guard_loop_read(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %preheader, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: preheader:
; ZERO-NEXT: br label %loop
; ZERO: loop:
; ZERO-NEXT: %i = phi i32
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; ZERO-NEXT: %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
; BASE-LABEL: @guard_loop_read(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %preheader, label %fail, !make.implicit !{{[0-9]+}}
; BASE: preheader:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: br label %loop
; BASE: loop:
; BASE-NEXT: %i = phi i32
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-NEXT: %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %preheader, label %fail, !make.implicit !2
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %loop ]
  %v = load i32, ptr addrspace(1) %w
  %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  %next = add i32 %i, 1
  %more = icmp ne i32 %next, %k
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %acc
fail:
  ret i32 0
}

; The loop that calls does not read the decoded reference itself. Its frame
; state still takes the wide value: a narrow slot would be a second copy of
; the reference alive up to the call.
define i32 @guard_loop_unused(ptr addrspace(3) %n, i32 %k) #0 {
; ZERO-LABEL: @guard_loop_unused(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %preheader, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: preheader:
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; ZERO: loop:
; ZERO-NEXT: %i = phi i32
; ZERO-NEXT: %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
; BASE-LABEL: @guard_loop_unused(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %preheader, label %fail, !make.implicit !{{[0-9]+}}
; BASE: preheader:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE: loop:
; BASE-NEXT: %i = phi i32
; BASE-NEXT: %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %preheader, label %fail, !make.implicit !2
preheader:
  %v = load i32, ptr addrspace(1) %w
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %loop ]
  %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  %next = add i32 %i, 1
  %more = icmp ne i32 %next, %k
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %acc
fail:
  ret i32 0
}

; The decoded reference is loaded inside the loop, and the call of the same
; turn reports it. Its frame state takes the wide value as well.
define i32 @guard_loop_local(ptr addrspace(1) %p, i32 %k) #0 {
; ZERO-LABEL: @guard_loop_local(
; ZERO: %n = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; ZERO-NEXT: %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
; BASE-LABEL: @guard_loop_local(
; BASE: %n = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-NEXT: %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %read ]
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  %v = load i32, ptr addrspace(1) %w
  %acc = call i32 @usei(i32 %v) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  %next = add i32 %i, 1
  %more = icmp ne i32 %next, %k
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %acc
fail:
  ret i32 0
}

; The call receives the decoded reference as an argument: the guard folds,
; and the frame state of the call takes the wide value that is alive at the
; call anyway.
define i32 @guard_call_argument(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_call_argument(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: %v = call i32 @use(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
; BASE-LABEL: @guard_call_argument(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %v = call i32 @use(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  %v = call i32 @use(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  ret i32 %v
fail:
  ret i32 0
}

; A call comes before the access.
define i32 @guard_after_call(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_after_call(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp eq ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: call void @poll()
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-LABEL: @guard_after_call(
; BASE-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: call void @poll()
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %read, !make.implicit !2
read:
  call void @poll()
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; No access needs the decoded reference: the decode goes away, and the frame
; state of the guard takes the narrow value.
define i32 @guard_no_access(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_no_access(
; ZERO-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; ZERO-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; ZERO: fail:
; ZERO-NEXT: call i32 (...) @llvm.experimental.deoptimize.i32() #{{[0-9]+}} [ "deopt"(i64 0, i32 5, i32 5, i64 16, ptr addrspace(3) %n) ]
; BASE-LABEL: @guard_no_access(
; BASE-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; BASE: fail:
; BASE-NEXT: call i32 (...) @llvm.experimental.deoptimize.i32() #{{[0-9]+}} [ "deopt"(i64 0, i32 5, i32 5, i64 16, ptr addrspace(3) %n) ]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %read, !make.implicit !2
read:
  ret i32 7
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32() #1 [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  ret i32 %d
}

; The access lies in a later block that the non-null successor dominates.
define i32 @guard_far_access(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_far_access(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: br label %use
; ZERO: use:
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-LABEL: @guard_far_access(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: br label %use
; BASE: use:
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  br label %use
use:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; The access lies at a constant offset from the decoded reference: the
; addressing mode takes the decode, and with a heap base register the guard
; compares the narrow value.
define i32 @guard_offset_access(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_offset_access(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: %f = getelementptr i32, ptr addrspace(1) %w, i64 16
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %f
; BASE-LABEL: @guard_offset_access(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %f = getelementptr i32, ptr addrspace(1) %w, i64 16
; BASE-NEXT: %v = load i32, ptr addrspace(1) %f
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  %f = getelementptr i32, ptr addrspace(1) %w, i64 16
  %v = load i32, ptr addrspace(1) %f
  ret i32 %v
fail:
  ret i32 0
}

; The reference is an array whose length is read behind the guard and whose
; element a second index addresses: the decode stays in a register as the
; base of the element address. With a heap base register the guard is
; compared in the narrow form all the same; the null-safe decode pays a
; select on every path, the explicit test a branch.
define i32 @guard_indexed_access(ptr addrspace(3) %n, i32 %i) #0 {
; ZERO-LABEL: @guard_indexed_access(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: %len.p = getelementptr i32, ptr addrspace(1) %w, i64 12
; ZERO-NEXT: %len = load i32, ptr addrspace(1) %len.p
; ZERO-NEXT: %base = getelementptr i32, ptr addrspace(1) %w, i64 16
; ZERO-NEXT: %p = getelementptr i32, ptr addrspace(1) %base, i32 %i
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %p
; BASE-LABEL: @guard_indexed_access(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %len.p = getelementptr i32, ptr addrspace(1) %w, i64 12
; BASE-NEXT: %len = load i32, ptr addrspace(1) %len.p
; BASE-NEXT: %base = getelementptr i32, ptr addrspace(1) %w, i64 16
; BASE-NEXT: %p = getelementptr i32, ptr addrspace(1) %base, i32 %i
; BASE-NEXT: %v = load i32, ptr addrspace(1) %p
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  %len.p = getelementptr i32, ptr addrspace(1) %w, i64 12
  %len = load i32, ptr addrspace(1) %len.p
  %base = getelementptr i32, ptr addrspace(1) %w, i64 16
  %p = getelementptr i32, ptr addrspace(1) %base, i32 %i
  %v = load i32, ptr addrspace(1) %p
  ret i32 %v
fail:
  ret i32 0
}

; The decoded reference reaches the access from a second path. Its wide form
; stays where both paths can use it.
define i32 @guard_shared_join(ptr addrspace(3) %n, i32 %k) #0 {
; ZERO-LABEL: @guard_shared_join(
; ZERO: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO: %test = icmp eq ptr addrspace(1) %w, null
; BASE-LABEL: @guard_shared_join(
; BASE: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE: %test = icmp eq ptr addrspace(1) %w, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %first = icmp eq i32 %k, 0
  br i1 %first, label %guard, label %join
guard:
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %read, !make.implicit !2
read:
  br label %join
fail:
  ret i32 0
join:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
}

; A JavaOp of the last lowering phase precedes the access. It is expanded
; in place, so the access stays behind the guard: with a zero heap base the
; guard keeps the wide form.
define hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n) nounwind "gc-leaf-function" "lower-phase"="9" {
  %p = ptrtoint ptr addrspace(3) %n to i32
  %q = zext i32 %p to i64
  %s = shl i64 %q, 3
  %w = inttoptr i64 %s to ptr addrspace(1)
  ret ptr addrspace(1) %w
}

define i32 @guard_javaop(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 {
; ZERO-LABEL: @guard_javaop(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp eq ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: %m.wide = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %m)
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-LABEL: @guard_javaop(
; BASE-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %m.wide = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %m)
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %read, !make.implicit !2
read:
  %m.wide = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %m)
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; A JavaOp with control flow precedes the access: the barrier of a reference
; store has this shape. The access cannot become the faulting check behind
; it, so with a heap base register the guard compares the narrow value.
define hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %addr) nounwind "gc-leaf-function" "lower-phase"="9" {
entry:
  %empty = icmp eq ptr addrspace(1) %addr, null
  br i1 %empty, label %done, label %slow
done:
  ret void
slow:
  ret void
}

define i32 @guard_barrier(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_barrier(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp eq ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %fail, label %write, !make.implicit !{{[0-9]+}}
; ZERO: write:
; ZERO-NEXT: call hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %w)
; BASE-LABEL: @guard_barrier(
; BASE-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %fail, label %write, !make.implicit !{{[0-9]+}}
; BASE: write:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: call hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %w)
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %write, !make.implicit !2
write:
  call hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %w)
  store i32 1, ptr addrspace(1) %w
  ret i32 1
fail:
  ret i32 0
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
attributes #1 = { "jeandle-implicit-null-check" }

; The compilation record: references are compressed, the heap base is zero.
!java-method-compilation = !{!0}
!0 = !{i1 true, i1 true}
; An older record without the heap-base flag.
!1 = !{i1 true}
!2 = !{}
