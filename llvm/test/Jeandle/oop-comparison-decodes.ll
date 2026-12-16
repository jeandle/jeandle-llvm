; RUN: opt -passes='jeandle-oop-comparisons,expand-narrow-oop-cast,function(gvn-hoist),function(jeandle-null-check-elimination),function(instsimplify),function(simplifycfg),function(jeandle-check-readiness),function(lower-atomic-oops),verify-jeandle-oop-casts,rewrite-statepoints-for-gc,function(jeandle-narrow-oop-marker),java-operation-lower<phase=9>,java-operation-deletion,function(tls-pointer-rewrite),function(instsimplify)' -verify-each -S %s | FileCheck %s

; A decode that only executes where the reference is known non-null loses
; the null-safe form of the JavaOp template once the template is expanded.
; The pipeline is the one that follows the comparisons in a compilation, and
; the heap base register makes that form worth removing.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare i64 @llvm.read_register.i64(metadata)
declare void @safepoint()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare void @sink(ptr addrspace(1))

define hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %narrow) nounwind "gc-leaf-function" "lower-phase"="9" {
entry:
  %p = ptrtoint ptr addrspace(3) %narrow to i32
  %q = zext i32 %p to i64
  %s = shl i64 %q, 3
  %base = call i64 @llvm.read_register.i64(metadata !0)
  %d = add i64 %s, %base
  %isnull = icmp eq ptr addrspace(3) %narrow, null
  %w = select i1 %isnull, i64 0, i64 %d
  %r = inttoptr i64 %w to ptr addrspace(1)
  ret ptr addrspace(1) %r
}

; The decode follows the null test into the non-null successor.
define i32 @read_after_test(ptr addrspace(3) %n) #0 {
; CHECK-LABEL: @read_after_test(
; CHECK: %empty = icmp eq ptr addrspace(3) %n, null
; CHECK-NEXT: br i1 %empty, label %common.ret, label %read
; CHECK: read:
; CHECK-NEXT: ptrtoint ptr addrspace(3) %n to i32
; CHECK-NOT: select
; CHECK: %value = load i32
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %w, null
  br i1 %empty, label %zero, label %read
read:
  %value = load i32, ptr addrspace(1) %w
  ret i32 %value
zero:
  ret i32 0
}

; The decode of the merged loop variable follows the loop test into the body.
define i32 @walk(ptr addrspace(3) %head) #0 {
; CHECK-LABEL: @walk(
; CHECK: loop:
; CHECK-NEXT: phi ptr addrspace(3)
; CHECK-NEXT: %acc = phi i32
; CHECK-NEXT: %again = icmp ne ptr addrspace(3)
; CHECK: body:
; CHECK-NEXT: ptrtoint ptr addrspace(3) %node.narrow to i32
; CHECK-NOT: select
; CHECK: exit:
entry:
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  br label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
  %again = icmp ne ptr addrspace(1) %node, null
  br i1 %again, label %body, label %exit
body:
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  br label %latch
latch:
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %loop
exit:
  ret i32 %acc
}

; A rotated walk decodes the merge in the loop head. The recorded fact that
; every input was non-null removes the null-safe form there. A comparison
; stating the same fact would be folded by the null check elimination, so
; the fact must outlive it.
define i32 @walk_rotated(ptr addrspace(1) %slot) #0 {
; CHECK-LABEL: @walk_rotated(
; CHECK: %head = load atomic ptr addrspace(3)
; CHECK-NEXT: %empty = icmp eq ptr addrspace(3) %head, null
; CHECK: loop:
; CHECK-NEXT: phi ptr addrspace(3)
; CHECK-NEXT: %acc = phi i32
; CHECK-NEXT: call void @llvm.assume(i1 true) [ "nonnull"(ptr addrspace(3) %node.narrow) ]
; CHECK-NEXT: ptrtoint ptr addrspace(3) %node.narrow to i32
; CHECK-NOT: select
; CHECK: %next = load atomic ptr addrspace(3)
; CHECK-NEXT: %again = icmp eq ptr addrspace(3) %next, null
entry:
  %head = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %head.wide, null
  br i1 %empty, label %exit, label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %latch
latch:
  %again = icmp eq ptr addrspace(1) %next.wide, null
  br i1 %again, label %exit, label %loop
exit:
  %result = phi i32 [ 0, %entry ], [ %sum, %latch ]
  ret i32 %result
}

; The loop head tests the next node and the backedge lies behind the poll
; blocks. The merged reference is non-null at the head, so its decode has
; no null-safe form there either, and the next node crosses the poll in the
; narrow form.
define i32 @walk_mined(ptr addrspace(1) %slot) #0 gc "hotspotgc" {
; CHECK-LABEL: @walk_mined(
; CHECK: %head = load atomic ptr addrspace(3)
; CHECK-NEXT: %empty = icmp eq ptr addrspace(3) %head, null
; CHECK: loop:
; CHECK-NEXT: %tick = phi i64
; CHECK-NEXT: %node.narrow = phi ptr addrspace(3)
; CHECK-NEXT: %acc = phi i32
; CHECK-NEXT: call void @llvm.assume(i1 true) [ "nonnull"(ptr addrspace(3) %node.narrow) ]
; CHECK-NEXT: ptrtoint ptr addrspace(3) %node.narrow to i32
; CHECK-NOT: select
; CHECK: %next = load atomic ptr addrspace(3)
; CHECK-NEXT: %again = icmp eq ptr addrspace(3) %next, null
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(3) %{{[^,)]*}})
; CHECK-SAME: "deopt"(i64 0, i32 20, i32 20, i64 16, ptr addrspace(3) %next
; CHECK-SAME: i64 458768, ptr addrspace(3) %next)
; CHECK: call coldcc ptr addrspace(3) @llvm.experimental.gc.relocate.p3
; CHECK-NOT: select
entry:
  %head = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %head.wide, null
  br i1 %empty, label %exit, label %loop
loop:
  %tick = phi i64 [ 0, %entry ], [ %tick.be, %backedge ]
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %backedge ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %backedge ]
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  %again = icmp eq ptr addrspace(1) %next.wide, null
  br i1 %again, label %exit, label %batch
batch:
  %tick.next = add nuw nsw i64 %tick, 1
  %done = icmp eq i64 %tick.next, 1000
  br i1 %done, label %poll, label %backedge
backedge:
  %tick.be = phi i64 [ %tick.next, %batch ], [ 0, %poll ]
  br label %loop
poll:
  call void @safepoint() [ "deopt"(i64 0, i32 20, i32 20, i64 12, ptr addrspace(1) %next.wide) ]
  br label %backedge
exit:
  %result = phi i32 [ 0, %entry ], [ %sum, %loop ]
  ret i32 %result
}

; A loop that ends at a sentinel reference. The comparisons with the
; sentinel do not tell that the loop variable is non-null. The call in the
; head keeps the decode of the merge there, and without a fact the decode
; keeps its null-safe form.
define i32 @walk_sentinel(ptr addrspace(1) %slot, ptr addrspace(1) %sentinel_slot) #0 gc "hotspotgc" {
; CHECK-LABEL: @walk_sentinel(
; CHECK: loop:
; CHECK: %node.narrow = phi ptr addrspace(3)
; CHECK-NEXT: %acc = phi i32
; CHECK-NOT: call void @llvm.assume
; CHECK: %isnull.i = icmp eq ptr addrspace(3) %node.narrow, null
; CHECK-NEXT: %w.i = select i1 %isnull.i, i64 0, i64 %d.i
entry:
  %head = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %sentinel = load atomic ptr addrspace(3), ptr addrspace(1) %sentinel_slot unordered, align 4
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  %sentinel.wide = addrspacecast ptr addrspace(3) %sentinel to ptr addrspace(1)
  %at_end = icmp eq ptr addrspace(1) %head.wide, %sentinel.wide
  br i1 %at_end, label %exit, label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
  call void @sink(ptr addrspace(1) %node)
  %guard = icmp ne ptr addrspace(1) %node, null
  br i1 %guard, label %body, label %npe, !make.implicit !2
npe:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32() #1 [ "deopt"(i64 0, i32 4, i32 4, i64 12, ptr addrspace(1) %node) ]
  ret i32 %d
body:
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %latch
latch:
  %again = icmp eq ptr addrspace(1) %next.wide, %sentinel.wide
  br i1 %again, label %exit, label %loop
exit:
  %result = phi i32 [ 0, %entry ], [ %sum, %latch ]
  ret i32 %result
}

; A reference that reaches its use from a null path keeps the null-safe form.
define i32 @read_after_join(ptr addrspace(3) %n, i1 %c) #0 {
; CHECK-LABEL: @read_after_join(
; CHECK: icmp eq ptr addrspace(3) %n, null
; CHECK-NEXT: select i1
; CHECK-NEXT: inttoptr i64
; CHECK-NEXT: %value = load i32
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %w, null
  br i1 %empty, label %join, label %other
other:
  br label %join
join:
  %decoded = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %value = load i32, ptr addrspace(1) %decoded
  ret i32 %value
}

; A null guard that the machine pass could fold into a faulting access in the
; wide form compares the narrow value: with a heap base register the access
; addresses through the heap base register, which the machine pass cannot
; fold, and the wide form pays the null-safe decode on every path.
define i32 @implicit_guard(ptr addrspace(3) %n) #0 {
; CHECK-LABEL: @implicit_guard(
; CHECK: %test = icmp ne ptr addrspace(3) %n, null
; CHECK-NEXT: br i1 %test, label %read, label %common.ret, !make.implicit !{{[0-9]+}}
; CHECK: read:
; CHECK-NEXT: ptrtoint ptr addrspace(3) %n to i32
; CHECK-NOT: select
; CHECK: %v = load i32
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
attributes #1 = { "jeandle-implicit-null-check" }
; References are compressed and the heap has a base register.
!java-method-compilation = !{!1}
!0 = !{!"heap-base"}
!1 = !{i1 true, i1 false}
!2 = !{}
