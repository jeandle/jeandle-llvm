; RUN: opt -passes=jeandle-oop-comparisons -verify-each -S %s | FileCheck %s --check-prefixes=COMMON,ZERO
; RUN: opt -passes='debugify,jeandle-oop-comparisons' -verify-each -S %s | FileCheck %s --check-prefix=DEBUG
; RUN: sed 's/^!java-method-compilation = !{!1}/!java-method-compilation = !{!2}/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefixes=COMMON,BASE
; RUN: sed 's/^!java-method-compilation = !{!1}/!java-method-compilation = !{!3}/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefixes=COMMON,ZERO
; RUN: sed 's/^!java-method-compilation = !{!1}/!java-method-compilation = !{!1, !2}/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefixes=COMMON,ZERO
; RUN: sed 's/^!java-method-compilation = !{!1}/!java-method-compilation = !{!2}/' %s | opt -passes='function(print<assumptions>),jeandle-oop-comparisons,function(print<assumptions>)' -verify-each -disable-output 2>&1 | FileCheck %s --check-prefix=CACHE

; The second dump must include the new nonnull bundles for retained decodes.
; CACHE-COUNT-2: Cached assumptions for function: walk_rotated
; CACHE-NEXT: i1 true
; CACHE-NEXT: Cached assumptions for function: walk_mined
; CACHE-NEXT: i1 true
; CACHE: Cached assumptions for function: nested_restored
; CACHE-NEXT: Cached assumptions for function: nested_kept
; CACHE-NEXT: i1 true
; CACHE-NEXT: Cached assumptions for function: nested_blocks

; References merged from decoded values keep the narrow representation across
; the merge when that takes a decode away. The decode of the merged reference
; moves to where the comparison proved it non-null; a merge whose decode
; stays in place is restored, unless a heap base register makes the null-safe
; decodes of its inputs worth replacing on their own.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

; The loop variable of a list walk is compared and decoded on the non-null
; edge only. With a heap base register the backedge carries the next node in
; the narrow form. A zero heap base would only move the shift of the decode
; from the backedge to the head, so the walk stays as it is.
define i32 @walk(ptr addrspace(3) %head) #0 {
; ZERO-LABEL: @walk(
; ZERO: %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
; ZERO: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
; ZERO-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
; ZERO-NEXT: %again = icmp ne ptr addrspace(1) %node, null
; ZERO-NOT: icmp {{eq|ne}} ptr addrspace(3)
; BASE-LABEL: @walk(
; BASE: entry:
; BASE-NEXT: br label %loop
; BASE: loop:
; BASE-NEXT: %node.narrow = phi ptr addrspace(3) [ %head, %entry ], [ %next, %latch ]
; BASE-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
; BASE-NEXT: %again = icmp ne ptr addrspace(3) %node.narrow, null
; BASE-NEXT: br i1 %again, label %body, label %exit
; BASE: body:
; BASE-NEXT: %node = addrspacecast ptr addrspace(3) %node.narrow to ptr addrspace(1)
; BASE-NEXT: %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
; BASE: latch:
; BASE-NEXT: br label %loop
; BASE: exit:
; BASE-NEXT: ret i32 %acc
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

; The merged reference is stored and tested. With a heap base register the
; merge keeps the narrow form, and both tests read it.
define i32 @encoded_merge(ptr addrspace(3) %a, i1 %c) #0 {
; COMMON-LABEL: @encoded_merge(
; COMMON: j:
; ZERO-NEXT: %m = phi ptr addrspace(1) [ %a.w, %l ], [ %b.w, %r ]
; ZERO-NEXT: %t = icmp eq ptr addrspace(1) %m, null
; ZERO-NEXT: %t2 = icmp eq ptr addrspace(1) %m, null
; ZERO-NOT: addrspacecast ptr addrspace(1) %m to ptr addrspace(3)
; BASE-NEXT: %m.narrow = phi ptr addrspace(3) [ %a, %l ], [ %a, %r ]
; BASE-NEXT: %t = icmp eq ptr addrspace(3) %m.narrow, null
; BASE-NEXT: %t2 = icmp eq ptr addrspace(3) %m.narrow, null
; BASE-NOT: addrspacecast
; COMMON-NEXT: %x = xor i1 %t, %t2
entry:
  %a.w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  br i1 %c, label %l, label %r
l:
  br label %j
r:
  %b.w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  br label %j
j:
  %m = phi ptr addrspace(1) [ %a.w, %l ], [ %b.w, %r ]
  %e = addrspacecast ptr addrspace(1) %m to ptr addrspace(3)
  %t = icmp eq ptr addrspace(3) %e, null
  %t2 = icmp eq ptr addrspace(1) %m, null
  %x = xor i1 %t, %t2
  %k = zext i1 %x to i32
  ret i32 %k
}

; Only the representation changes. Preserve the choice's profile and location.
define i1 @chosen(ptr addrspace(1) %a, i1 %c) #0 {
; DEBUG-LABEL: @chosen(
; DEBUG: %r.narrow = select i1 %c, ptr addrspace(3) %x, ptr addrspace(3) null, !dbg !{{[0-9]+}}
; COMMON-LABEL: @chosen(
; COMMON: %x = load atomic ptr addrspace(3)
; COMMON-NEXT: %r.narrow = select i1 %c, ptr addrspace(3) %x, ptr addrspace(3) null, !prof ![[WEIGHTS:[0-9]+]]{{$}}
; COMMON-NEXT: %empty = icmp eq ptr addrspace(3) %r.narrow, null
  %x = load atomic ptr addrspace(3), ptr addrspace(1) %a unordered, align 4
  %x.wide = addrspacecast ptr addrspace(3) %x to ptr addrspace(1)
  %r = select i1 %c, ptr addrspace(1) %x.wide, ptr addrspace(1) null, !prof !8, !wide.only !4
  %empty = icmp eq ptr addrspace(1) %r, null
  ret i1 %empty
}

; The dereference of the merged reference follows its null test, which the
; profile takes for the likely path.
define i32 @chosen_read(ptr addrspace(1) %a, ptr addrspace(1) %b, i1 %c) #0 {
; COMMON-LABEL: @chosen_read(
; COMMON: %x = load atomic ptr addrspace(3)
; COMMON-NEXT: %y = load atomic ptr addrspace(3)
; COMMON-NEXT: %r.narrow = select i1 %c, ptr addrspace(3) %x, ptr addrspace(3) %y
; COMMON-NEXT: %empty = icmp eq ptr addrspace(3) %r.narrow, null
; COMMON-NEXT: br i1 %empty, label %zero, label %read, !prof !{{[0-9]+}}
; COMMON: read:
; COMMON-NEXT: %r = addrspacecast ptr addrspace(3) %r.narrow to ptr addrspace(1)
; COMMON-NEXT: %value = load i32, ptr addrspace(1) %r
  %x = load atomic ptr addrspace(3), ptr addrspace(1) %a unordered, align 4
  %y = load atomic ptr addrspace(3), ptr addrspace(1) %b unordered, align 4
  %x.wide = addrspacecast ptr addrspace(3) %x to ptr addrspace(1)
  %y.wide = addrspacecast ptr addrspace(3) %y to ptr addrspace(1)
  %r = select i1 %c, ptr addrspace(1) %x.wide, ptr addrspace(1) %y.wide
  %empty = icmp eq ptr addrspace(1) %r, null
  br i1 %empty, label %zero, label %read, !prof !8
read:
  %value = load i32, ptr addrspace(1) %r
  ret i32 %value
zero:
  ret i32 0
}

; Without a profile the non-null path may be the common one. The two decodes
; of the inputs are worth what the one decode of the merge costs.
define i32 @chosen_read_unprofiled(ptr addrspace(1) %a, ptr addrspace(1) %b, i1 %c) #0 {
; ZERO-LABEL: @chosen_read_unprofiled(
; ZERO: %x.wide = addrspacecast ptr addrspace(3) %x to ptr addrspace(1)
; ZERO-NEXT: %y.wide = addrspacecast ptr addrspace(3) %y to ptr addrspace(1)
; ZERO-NEXT: %r = select i1 %c, ptr addrspace(1) %x.wide, ptr addrspace(1) %y.wide
; ZERO-NEXT: %empty = icmp eq ptr addrspace(1) %r, null
; BASE-LABEL: @chosen_read_unprofiled(
; BASE: %r.narrow = select i1 %c, ptr addrspace(3) %x, ptr addrspace(3) %y
; BASE-NEXT: %empty = icmp eq ptr addrspace(3) %r.narrow, null
; BASE: read:
; BASE-NEXT: %r = addrspacecast ptr addrspace(3) %r.narrow to ptr addrspace(1)
  %x = load atomic ptr addrspace(3), ptr addrspace(1) %a unordered, align 4
  %y = load atomic ptr addrspace(3), ptr addrspace(1) %b unordered, align 4
  %x.wide = addrspacecast ptr addrspace(3) %x to ptr addrspace(1)
  %y.wide = addrspacecast ptr addrspace(3) %y to ptr addrspace(1)
  %r = select i1 %c, ptr addrspace(1) %x.wide, ptr addrspace(1) %y.wide
  %empty = icmp eq ptr addrspace(1) %r, null
  br i1 %empty, label %zero, label %read
read:
  %value = load i32, ptr addrspace(1) %r
  ret i32 %value
zero:
  ret i32 0
}

; Choosing between two loop-invariant references must not introduce a
; decode on each non-null iteration.
define void @invariant_choice(ptr addrspace(3) %a, ptr addrspace(3) %b, ptr %flags, i64 %n) #0 {
; COMMON-LABEL: @invariant_choice(
; COMMON: entry:
; COMMON-NEXT: %x = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
; COMMON-NEXT: %y = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
; COMMON-NEXT: br label %loop
; COMMON: loop:
; COMMON: %v = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %y
; COMMON-NEXT: %ok = icmp ne ptr addrspace(1) %v, null
; COMMON: use:
; COMMON-NEXT: call void @leaf(ptr addrspace(1) %v)
entry:
  %x = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %y = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %latch ]
  %p = getelementptr i8, ptr %flags, i64 %i
  %c = load i1, ptr %p
  %v = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %y
  %ok = icmp ne ptr addrspace(1) %v, null
  br i1 %ok, label %use, label %latch
use:
  call void @leaf(ptr addrspace(1) %v)
  br label %latch
latch:
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; Eliminating the decode of the other operand would still leave a new
; decode of the PHI inside the loop.
define i1 @invariant_phi(ptr addrspace(3) %a, ptr addrspace(3) %b, ptr addrspace(3) %needle, i1 %more) #0 {
; COMMON-LABEL: @invariant_phi(
; COMMON: loop:
; COMMON-NEXT: %v = phi ptr addrspace(1) [ %x, %entry ], [ %y, %loop ]
; COMMON-NEXT: call void @leaf(ptr addrspace(1) %v)
; COMMON-NEXT: %same = icmp eq ptr addrspace(1) %v, %w
entry:
  %x = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %y = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %w = addrspacecast ptr addrspace(3) %needle to ptr addrspace(1)
  br label %loop
loop:
  %v = phi ptr addrspace(1) [ %x, %entry ], [ %y, %loop ]
  call void @leaf(ptr addrspace(1) %v)
  %same = icmp eq ptr addrspace(1) %v, %w
  %again = and i1 %same, %more
  br i1 %again, label %loop, label %exit
exit:
  ret i1 %same
}

; A comparison alone can use the narrow choice without any decode.
define i1 @invariant_choice_test(ptr addrspace(3) %a, ptr addrspace(3) %b, ptr %flags) #0 {
; COMMON-LABEL: @invariant_choice_test(
; COMMON-NOT: addrspacecast
; COMMON: %v.narrow = select i1 %c, ptr addrspace(3) %a, ptr addrspace(3) %b
; COMMON-NEXT: %ok = icmp ne ptr addrspace(3) %v.narrow, null
entry:
  %x = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %y = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  br label %loop
loop:
  %c = load volatile i1, ptr %flags
  %v = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %y
  %ok = icmp ne ptr addrspace(1) %v, null
  br i1 %ok, label %loop, label %exit
exit:
  ret i1 %c
}

declare void @leaf(ptr addrspace(1)) "gc-leaf-function"

; An input that is wide to begin with has no narrow form to merge.
define i1 @argument_input(ptr addrspace(1) %arg, ptr addrspace(3) %n, i1 %c) #0 {
; COMMON-LABEL: @argument_input(
; COMMON-NEXT: %n.wide = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; COMMON-NEXT: %r = select i1 %c, ptr addrspace(1) %n.wide, ptr addrspace(1) %arg
; COMMON-NEXT: %empty = icmp eq ptr addrspace(1) %r, null
  %n.wide = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %r = select i1 %c, ptr addrspace(1) %n.wide, ptr addrspace(1) %arg
  %empty = icmp eq ptr addrspace(1) %r, null
  ret i1 %empty
}

; Neither the incoming comparisons nor the comparison of the merged value
; can use a narrow operand. Keep the two decodes and reuse them at the join.
define i1 @wide_comparisons(i1 %choose, ptr addrspace(3) %a, ptr addrspace(3) %b,
                            ptr addrspace(1) %wide, ptr addrspace(1) %needle) #0 {
; COMMON-LABEL: @wide_comparisons(
; COMMON: %da = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
; COMMON-NEXT: %ca = icmp eq ptr addrspace(1) %da, %wide
; COMMON: %db = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
; COMMON-NEXT: %cb = icmp eq ptr addrspace(1) %db, %wide
; COMMON: join:
; COMMON-NEXT: %m = phi ptr addrspace(1) [ %da, %left ], [ %db, %right ]
; COMMON-NEXT: %side = phi i1 [ %ca, %left ], [ %cb, %right ]
; COMMON-NEXT: %cmp = icmp eq ptr addrspace(1) %m, %needle
entry:
  br i1 %choose, label %left, label %right
left:
  %da = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %ca = icmp eq ptr addrspace(1) %da, %wide
  br label %join
right:
  %db = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %cb = icmp eq ptr addrspace(1) %db, %wide
  br label %join
join:
  %m = phi ptr addrspace(1) [ %da, %left ], [ %db, %right ]
  %side = phi i1 [ %ca, %left ], [ %cb, %right ]
  %cmp = icmp eq ptr addrspace(1) %m, %needle
  %r = xor i1 %side, %cmp
  ret i1 %r
}

; The first non-null test lies beyond the dominator search budget. The
; merge has no comparison of its own, so it needs both guards to narrow.
define ptr addrspace(1) @distant_guard(i1 %choose, ptr addrspace(3) %a, ptr addrspace(3) %b) #0 {
; COMMON-LABEL: @distant_guard(
; COMMON: join:
; COMMON-NEXT: %m = phi ptr addrspace(1)
; COMMON-NEXT: ret ptr addrspace(1) %m
entry:
  br i1 %choose, label %left, label %right
left:
  %da = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %ca = icmp ne ptr addrspace(1) %da, null
  br i1 %ca, label %b1, label %exit
b1: br label %b2
b2: br label %b3
b3: br label %b4
b4: br label %b5
b5: br label %b6
b6: br label %b7
b7: br label %b8
b8: br label %b9
b9: br label %b10
b10: br label %b11
b11: br label %b12
b12: br label %b13
b13: br label %b14
b14: br label %b15
b15: br label %b16
b16: br label %b17
b17: br label %join
right:
  %db = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %cb = icmp ne ptr addrspace(1) %db, null
  br i1 %cb, label %join, label %exit
join:
  %m = phi ptr addrspace(1) [ %da, %b17 ], [ %db, %right ]
  ret ptr addrspace(1) %m
exit:
  ret ptr addrspace(1) null
}

; Another PHI of the block takes the merged reference on an incoming edge,
; where a decode after the PHIs is not available.
define i32 @twin(ptr addrspace(3) %head) #0 {
; COMMON-LABEL: @twin(
; COMMON: loop:
; COMMON-NEXT: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
; COMMON-NEXT: %prev = phi ptr addrspace(1) [ %head.wide, %entry ], [ %node, %latch ]
; COMMON-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
; COMMON-NEXT: %again = icmp ne ptr addrspace(1) %node, null
entry:
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  br label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
  %prev = phi ptr addrspace(1) [ %head.wide, %entry ], [ %node, %latch ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
  %again = icmp ne ptr addrspace(1) %node, null
  br i1 %again, label %body, label %exit
body:
  %prev.ptr = getelementptr i32, ptr addrspace(1) %prev, i64 12
  %before = load i32, ptr addrspace(1) %prev.ptr
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %before, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  br label %latch
latch:
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %loop
exit:
  ret i32 %acc
}

; The loop variable is compared once more in the body, against a reference
; of its own. The second comparison takes that reference's decode away, so
; the merge pays off in both modes.
define i32 @two_compares(ptr addrspace(3) %head, ptr addrspace(1) %slot) #0 {
; ZERO-LABEL: @two_compares(
; ZERO: loop:
; ZERO-NEXT: %node.narrow = phi ptr addrspace(3) [ %head, %entry ], [ %next, %latch ]
; ZERO-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
; ZERO-NEXT: %node = addrspacecast ptr addrspace(3) %node.narrow to ptr addrspace(1)
; ZERO-NEXT: %again = icmp ne ptr addrspace(1) %node, null
; ZERO: body:
; ZERO-NEXT: %sentinel = load atomic ptr addrspace(3)
; ZERO-NEXT: %same = icmp eq ptr addrspace(3) %node.narrow, %sentinel
; ZERO-NOT: addrspacecast ptr addrspace(3) %sentinel
; BASE-LABEL: @two_compares(
; BASE: loop:
; BASE-NEXT: %node.narrow = phi ptr addrspace(3) [ %head, %entry ], [ %next, %latch ]
; BASE-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
; BASE-NEXT: %again = icmp ne ptr addrspace(3) %node.narrow, null
; BASE: body:
; BASE-NEXT: %node = addrspacecast ptr addrspace(3) %node.narrow to ptr addrspace(1)
; BASE-NEXT: %sentinel = load atomic ptr addrspace(3)
; BASE-NEXT: %same = icmp eq ptr addrspace(3) %node.narrow, %sentinel
; BASE-NOT: addrspacecast
entry:
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  br label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
  %again = icmp ne ptr addrspace(1) %node, null
  br i1 %again, label %body, label %exit
body:
  %sentinel = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %sentinel.wide = addrspacecast ptr addrspace(3) %sentinel to ptr addrspace(1)
  %same = icmp eq ptr addrspace(1) %node, %sentinel.wide
  %bonus = select i1 %same, i32 1, i32 0
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %bonus
  %total = add i32 %sum, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  br label %latch
latch:
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %loop
exit:
  ret i32 %acc
}

; A rotated walk tests each input where it is produced, before the edge into
; the merge. Every incoming reference is then non-null, which is recorded for
; the later simplifiers: the decode of the merge needs no null-safe form.
; That replaces the null-safe decodes of the inputs, which is worth doing
; with a heap base register only.
define i32 @walk_rotated(ptr addrspace(1) %slot) #0 {
; ZERO-LABEL: @walk_rotated(
; ZERO: %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
; ZERO: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
; ZERO: latch:
; ZERO-NEXT: %again = icmp eq ptr addrspace(1) %next.wide, null
; ZERO-NOT: call void @llvm.assume
; BASE-LABEL: @walk_rotated(
; BASE: %head = load atomic ptr addrspace(3)
; BASE-NEXT: %empty = icmp eq ptr addrspace(3) %head, null
; BASE-NEXT: br i1 %empty, label %exit, label %loop
; BASE: loop:
; BASE-NEXT: %node.narrow = phi ptr addrspace(3) [ %head, %entry ], [ %next, %latch ]
; BASE-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
; BASE-NEXT: call void @llvm.assume(i1 true) [ "nonnull"(ptr addrspace(3) %node.narrow) ]
; BASE-NEXT: %node = addrspacecast ptr addrspace(3) %node.narrow to ptr addrspace(1)
; BASE-NEXT: %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
; BASE: %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
; BASE: latch:
; BASE-NEXT: %again = icmp eq ptr addrspace(3) %next, null
; BASE-NEXT: br i1 %again, label %exit, label %loop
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

; A strip-mined walk tests the next node in the loop head and reaches the
; backedge through the poll blocks. The test of the head still guards the
; incoming edge, whatever lies between the two.
define i32 @walk_mined(ptr addrspace(1) %slot) #0 {
; ZERO-LABEL: @walk_mined(
; ZERO: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %backedge ]
; ZERO: %again = icmp eq ptr addrspace(1) %next.wide, null
; ZERO-NOT: call void @llvm.assume
; BASE-LABEL: @walk_mined(
; BASE: %head = load atomic ptr addrspace(3)
; BASE-NEXT: %empty = icmp eq ptr addrspace(3) %head, null
; BASE-NEXT: br i1 %empty, label %exit, label %loop
; BASE: loop:
; BASE-NEXT: %tick = phi i64 [ 0, %entry ], [ %tick.be, %backedge ]
; BASE-NEXT: %node.narrow = phi ptr addrspace(3) [ %head, %entry ], [ %next, %backedge ]
; BASE-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %backedge ]
; BASE-NEXT: call void @llvm.assume(i1 true) [ "nonnull"(ptr addrspace(3) %node.narrow) ]
; BASE-NEXT: %node = addrspacecast ptr addrspace(3) %node.narrow to ptr addrspace(1)
; BASE-NEXT: %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
; BASE: %next = load atomic ptr addrspace(3)
; BASE-NEXT: %again = icmp eq ptr addrspace(3) %next, null
; BASE-NEXT: br i1 %again, label %exit, label %batch
; BASE: batch:
; BASE-NEXT: %tick.next = add nuw nsw i64 %tick, 1
; BASE-NEXT: %done = icmp eq i64 %tick.next, 1000
; BASE-NEXT: br i1 %done, label %poll, label %backedge
; BASE-NOT: addrspacecast
; BASE: poll:
; BASE-NEXT: call void @safepoint() [ "deopt"(i64 0, i32 20, i32 20, i64 16, ptr addrspace(3) %next) ]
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

; The next node is dereferenced before the backedge, so it keeps its wide
; form there. With a heap base register the merge still spares the tests of
; the inputs the null-safe decodes.
define i32 @walk_deref_next(ptr addrspace(1) %slot) #0 {
; COMMON-LABEL: @walk_deref_next(
; ZERO: loop:
; ZERO-NEXT: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %backedge ]
; ZERO-NEXT: %acc = phi i32
; ZERO: %again = icmp eq ptr addrspace(1) %next.wide, null
; ZERO-NEXT: br i1 %again, label %exit, label %use
; ZERO-NOT: call void @llvm.assume
; BASE: loop:
; BASE-NEXT: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %backedge ]
; BASE-NEXT: %acc = phi i32
; BASE: %next = load atomic ptr addrspace(3)
; BASE-NEXT: %again = icmp eq ptr addrspace(3) %next, null
; BASE-NEXT: br i1 %again, label %exit, label %use
; BASE: use:
; BASE-NEXT: %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
; BASE-NEXT: %extra.ptr = getelementptr i32, ptr addrspace(1) %next.wide, i64 12
; BASE-NOT: call void @llvm.assume
entry:
  %head = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %head.wide, null
  br i1 %empty, label %exit, label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %backedge ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %backedge ]
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  %again = icmp eq ptr addrspace(1) %next.wide, null
  br i1 %again, label %exit, label %use
use:
  %extra.ptr = getelementptr i32, ptr addrspace(1) %next.wide, i64 12
  %extra = load i32, ptr addrspace(1) %extra.ptr
  %total = add i32 %sum, %extra
  br label %backedge
backedge:
  br label %loop
exit:
  %result = phi i32 [ 0, %entry ], [ %sum, %loop ]
  ret i32 %result
}

; The null successor of the loop test finds its way back to the backedge.
; The next node is not known non-null there, and the merge keeps its wide
; form.
define i32 @walk_rejoin(ptr addrspace(3) %head, i1 %retry) #0 {
; COMMON-LABEL: @walk_rejoin(
; COMMON: loop:
; COMMON-NEXT: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.decoded, %backedge ]
; COMMON-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %backedge ]
; COMMON: %again = icmp eq ptr addrspace(3) %next, null
; COMMON-NEXT: br i1 %again, label %restart, label %backedge
; COMMON-NOT: call void @llvm.assume
entry:
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  br label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.decoded, %backedge ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %backedge ]
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  %again = icmp eq ptr addrspace(1) %next.wide, null
  br i1 %again, label %restart, label %backedge
backedge:
  %next.decoded = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %loop
restart:
  br i1 %retry, label %exit, label %backedge
exit:
  ret i32 %acc
}

; Without a test on the way in, the merge may be null where it is decoded.
; The input decodes only feed the merge, so nothing is gained.
define i32 @walk_unguarded(ptr addrspace(1) %slot) #0 {
; COMMON-LABEL: @walk_unguarded(
; COMMON: loop:
; COMMON-NEXT: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
; COMMON-NOT: call void @llvm.assume
entry:
  %head = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  br label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %latch
latch:
  br label %loop
}

; A loop that ends at a sentinel reference. The comparisons with the
; sentinel say nothing about null, so the merge has no non-null fact and is
; not worth rewriting on its own.
define i32 @walk_sentinel(ptr addrspace(1) %slot, ptr addrspace(1) %sentinel_slot) #0 {
; COMMON-LABEL: @walk_sentinel(
; COMMON: %at_end = icmp eq ptr addrspace(3) %head, %sentinel
; COMMON: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
; COMMON-NOT: call void @llvm.assume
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

; A select merges the loop variable with null behind its null test. The
; loop keeps a wide form for the call, so it is restored, and the select
; that reads its narrow form is restored with it.
define i32 @nested_restored(ptr addrspace(1) %slot, i1 %c) #0 {
; COMMON-LABEL: @nested_restored(
; COMMON: loop:
; COMMON-NEXT: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
; COMMON: %chosen = select i1 %c, ptr addrspace(1) %node, ptr addrspace(1) null
; COMMON-NEXT: %chosen.null = icmp eq ptr addrspace(1) %chosen, null
; COMMON-NOT: call void @llvm.assume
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
  %chosen = select i1 %c, ptr addrspace(1) %node, ptr addrspace(1) null
  %chosen.null = icmp eq ptr addrspace(1) %chosen, null
  br i1 %chosen.null, label %skip, label %use
use:
  %chosen.ptr = getelementptr i32, ptr addrspace(1) %chosen, i64 16
  %chosen.value = load i32, ptr addrspace(1) %chosen.ptr
  br label %skip
skip:
  %picked = phi i32 [ 0, %loop ], [ %chosen.value, %use ]
  %sum = add i32 %acc, %picked
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  call void @sink(ptr addrspace(1) %next.wide)
  br label %latch
latch:
  %again = icmp eq ptr addrspace(1) %next.wide, null
  br i1 %again, label %exit, label %loop
exit:
  %result = phi i32 [ 0, %entry ], [ %sum, %latch ]
  ret i32 %result
}

; Without the call both merges stay: the select reads the narrow loop
; variable, and the decode behind its null test needs no null-safe form.
define i32 @nested_kept(ptr addrspace(1) %slot, i1 %c) #0 {
; ZERO-LABEL: @nested_kept(
; ZERO: loop:
; ZERO-NEXT: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
; ZERO: %chosen = select i1 %c, ptr addrspace(1) %node, ptr addrspace(1) null
; ZERO-NOT: call void @llvm.assume
; BASE-LABEL: @nested_kept(
; BASE: loop:
; BASE-NEXT: %node.narrow = phi ptr addrspace(3) [ %head, %entry ], [ %next, %latch ]
; BASE-NEXT: %acc = phi i32
; BASE-NEXT: call void @llvm.assume(i1 true) [ "nonnull"(ptr addrspace(3) %node.narrow) ]
; BASE: %chosen.narrow = select i1 %c, ptr addrspace(3) %node.narrow, ptr addrspace(3) null
; BASE-NEXT: %chosen.null = icmp eq ptr addrspace(3) %chosen.narrow, null
; BASE: use:
; BASE-NEXT: %chosen = addrspacecast ptr addrspace(3) %chosen.narrow to ptr addrspace(1)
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
  %chosen = select i1 %c, ptr addrspace(1) %node, ptr addrspace(1) null
  %chosen.null = icmp eq ptr addrspace(1) %chosen, null
  br i1 %chosen.null, label %skip, label %use
use:
  %chosen.ptr = getelementptr i32, ptr addrspace(1) %chosen, i64 16
  %chosen.value = load i32, ptr addrspace(1) %chosen.ptr
  br label %skip
skip:
  %picked = phi i32 [ 0, %loop ], [ %chosen.value, %use ]
  %sum = add i32 %acc, %picked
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

; A merge in a later block reads the narrow form of the loop variable. The
; loop keeps a wide form for the call, so both merges are restored.
define i32 @nested_blocks(ptr addrspace(1) %slot, i1 %c) #0 {
; COMMON-LABEL: @nested_blocks(
; COMMON: %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
; COMMON: choose:
; COMMON-NEXT: %chosen = select i1 %c, ptr addrspace(1) %node, ptr addrspace(1) null
; COMMON-NEXT: %chosen.null = icmp eq ptr addrspace(1) %chosen, null
; COMMON-NOT: addrspacecast ptr addrspace(3) %node
; COMMON-NOT: call void @llvm.assume
entry:
  %head = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %head.wide, null
  br i1 %empty, label %exit, label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
  %acc = phi i32 [ 0, %entry ], [ %total, %latch ]
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  call void @sink(ptr addrspace(1) %next.wide)
  br i1 %c, label %choose, label %latch
choose:
  %chosen = select i1 %c, ptr addrspace(1) %node, ptr addrspace(1) null
  %chosen.null = icmp eq ptr addrspace(1) %chosen, null
  br i1 %chosen.null, label %latch, label %use
use:
  %chosen.ptr = getelementptr i32, ptr addrspace(1) %chosen, i64 16
  %chosen.value = load i32, ptr addrspace(1) %chosen.ptr
  br label %latch
latch:
  %picked = phi i32 [ 0, %loop ], [ 0, %choose ], [ %chosen.value, %use ]
  %total = add i32 %sum, %picked
  %again = icmp eq ptr addrspace(1) %next.wide, null
  br i1 %again, label %exit, label %loop
exit:
  %result = phi i32 [ 0, %entry ], [ %total, %latch ]
  ret i32 %result
}

; A loop-carried reference that one backedge keeps unchanged is merged with
; its own value on that edge. The decodes of the merged reference are call
; arguments, so the merge is restored in every heap mode.
define i32 @selfref_restored(ptr addrspace(1) %slot, i1 %c) #0 {
; COMMON-LABEL: @selfref_restored(
; COMMON: %cur = phi ptr addrspace(1) [ %head.wide, %entry ], [ %cur, %keep ], [ %next.wide, %advance ]
; COMMON-NOT: addrspacecast ptr addrspace(3) %cur
; COMMON-NOT: call void @llvm.assume
entry:
  %head = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  call void @sink(ptr addrspace(1) %head.wide)
  br label %loop
loop:
  %cur = phi ptr addrspace(1) [ %head.wide, %entry ], [ %cur, %keep ], [ %next.wide, %advance ]
  call void @sink(ptr addrspace(1) %cur)
  %isnull = icmp eq ptr addrspace(1) %cur, null
  br i1 %isnull, label %exit, label %body
body:
  br i1 %c, label %keep, label %advance
keep:
  br label %loop
advance:
  %next.ptr = getelementptr i8, ptr addrspace(1) %cur, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %loop
exit:
  ret i32 0
}

; The same loop without the calls: with a heap base register the comparison
; takes the decode away, and the narrow merge names itself on the edge that
; keeps the value.
define i32 @selfref_kept(ptr addrspace(1) %slot, i1 %c) #0 {
; ZERO-LABEL: @selfref_kept(
; ZERO: %cur = phi ptr addrspace(1) [ %head.wide, %entry ], [ %cur, %keep ], [ %next.wide, %advance ]
; ZERO-NOT: addrspacecast ptr addrspace(3) %cur
; BASE-LABEL: @selfref_kept(
; BASE: loop:
; BASE-NEXT: %cur.narrow = phi ptr addrspace(3) [ %head, %entry ], [ %cur.narrow, %keep ], [ %next, %advance ]
; BASE-NEXT: %isnull = icmp eq ptr addrspace(3) %cur.narrow, null
; BASE-NEXT: br i1 %isnull, label %exit, label %body
; BASE: body:
; BASE-NEXT: %cur = addrspacecast ptr addrspace(3) %cur.narrow to ptr addrspace(1)
; BASE-NOT: call void @llvm.assume
entry:
  %head = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  br label %loop
loop:
  %cur = phi ptr addrspace(1) [ %head.wide, %entry ], [ %cur, %keep ], [ %next.wide, %advance ]
  %isnull = icmp eq ptr addrspace(1) %cur, null
  br i1 %isnull, label %exit, label %body
body:
  br i1 %c, label %keep, label %advance
keep:
  br label %loop
advance:
  %next.ptr = getelementptr i8, ptr addrspace(1) %cur, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  br label %loop
exit:
  ret i32 0
}

; The inputs of a guarded merge keep their wide form for the loads. An
; unrelated decode is erased earlier in the function; what the merge saves
; does not depend on it.
define i32 @restored_after_erasure(ptr addrspace(1) %p, i1 %c) #0 {
; COMMON-LABEL: @restored_after_erasure(
; COMMON-NEXT: entry:
; COMMON-NEXT: %q = load atomic ptr addrspace(3)
; COMMON-NEXT: %q.t = icmp eq ptr addrspace(3) %q, null
; COMMON: start:
; COMMON-NEXT: %a = load atomic ptr addrspace(3)
; ZERO-NEXT: %a.w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
; ZERO-NEXT: %a.t = icmp eq ptr addrspace(1) %a.w, null
; BASE-NEXT: %a.t = icmp eq ptr addrspace(3) %a, null
; COMMON: trap:
; COMMON-NEXT: %l = phi ptr addrspace(1) [ %a.w, %a.nn ], [ %b.w, %b.nn2 ]
; COMMON-NOT: phi ptr addrspace(3)
; COMMON-NOT: call void @llvm.assume
entry:
  %q = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
  %q.w = addrspacecast ptr addrspace(3) %q to ptr addrspace(1)
  %q.t = icmp eq ptr addrspace(1) %q.w, null
  br i1 %q.t, label %z, label %start
start:
  %a = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
  %a.w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %a.t = icmp eq ptr addrspace(1) %a.w, null
  br i1 %a.t, label %z, label %a.nn
a.nn:
  %a.g = getelementptr i8, ptr addrspace(1) %a.w, i64 8
  %a.v = load i32, ptr addrspace(1) %a.g
  br i1 %c, label %trap, label %b.nn
b.nn:
  %b = load atomic ptr addrspace(3), ptr addrspace(1) %p unordered, align 4
  %b.w = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %b.t = icmp eq ptr addrspace(1) %b.w, null
  br i1 %b.t, label %z, label %b.nn2
b.nn2:
  %b.g = getelementptr i8, ptr addrspace(1) %b.w, i64 8
  %b.v = load i32, ptr addrspace(1) %b.g
  br label %trap
trap:
  %l = phi ptr addrspace(1) [ %a.w, %a.nn ], [ %b.w, %b.nn2 ]
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -1) [ "deopt"(i64 1, i32 3, i32 3, i64 12, ptr addrspace(1) %l) ]
  ret i32 %d
z:
  ret i32 0
}

; The first select loses its decode. Once that decision is final, the
; second comparison can retire %shared even though %y must stay wide.
define i1 @last_pending(ptr addrspace(3) %a, ptr addrspace(3) %b, i1 %cond) #0 {
; COMMON-LABEL: @last_pending(
; COMMON-NEXT: %x.narrow = select i1 %cond, ptr addrspace(3) %b, ptr addrspace(3) null
; COMMON-NEXT: %y.narrow = select i1 %cond, ptr addrspace(3) null, ptr addrspace(3) %b
; COMMON-NEXT: %y = addrspacecast ptr addrspace(3) %y.narrow to ptr addrspace(1)
; COMMON-NEXT: %first = icmp eq ptr addrspace(3) %x.narrow, %a
; COMMON-NEXT: %last = icmp eq ptr addrspace(3) %y.narrow, %a
; COMMON-NEXT: call void @sink(ptr addrspace(1) %y)
  %shared = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %w = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %x = select i1 %cond, ptr addrspace(1) %w, ptr addrspace(1) null
  %y = select i1 %cond, ptr addrspace(1) null, ptr addrspace(1) %w
  %first = icmp eq ptr addrspace(1) %x, %shared
  %last = icmp eq ptr addrspace(1) %y, %shared
  call void @sink(ptr addrspace(1) %y)
  %r = or i1 %first, %last
  ret i1 %r
}

; Both operands wait for the same comparison to become available.
define i1 @two_pending(ptr addrspace(3) %a, ptr addrspace(3) %b, i1 %cond) #0 {
; COMMON-LABEL: @two_pending(
; COMMON: %same = icmp eq ptr addrspace(3) %x.narrow, %y.narrow
  %v = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %w = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %x = select i1 %cond, ptr addrspace(1) %v, ptr addrspace(1) null
  %y = select i1 %cond, ptr addrspace(1) null, ptr addrspace(1) %w
  %same = icmp eq ptr addrspace(1) %x, %y
  ret i1 %same
}

; Two uses of one pending decode belong to just one comparison.
define i1 @self_pending(ptr addrspace(3) %a, i1 %cond) #0 {
; COMMON-LABEL: @self_pending(
; COMMON: %same = icmp eq ptr addrspace(3) %x.narrow, %x.narrow
  %v = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %x = select i1 %cond, ptr addrspace(1) %v, ptr addrspace(1) null
  %same = icmp eq ptr addrspace(1) %x, %x
  ret i1 %same
}

declare void @sink(ptr addrspace(1))
declare void @safepoint()
declare i32 @llvm.experimental.deoptimize.i32(...)

; A null guard on a merged reference. With a heap base register the guard
; compares the narrow merge and the decode follows the test into the body;
; with a zero heap base the wide comparison stays for the machine pass.
define i32 @merged_guard(ptr addrspace(3) %head) #0 {
; ZERO-LABEL: @merged_guard(
; ZERO: %node = phi ptr addrspace(1)
; ZERO-NEXT: %acc = phi i32
; ZERO-NEXT: %guard = icmp ne ptr addrspace(1) %node, null
; ZERO-NEXT: br i1 %guard, label %body, label %npe, !make.implicit !{{[0-9]+}}
; ZERO: body:
; ZERO-NEXT: %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
; BASE-LABEL: @merged_guard(
; BASE: loop:
; BASE-NEXT: %node.narrow = phi ptr addrspace(3)
; BASE-NEXT: %acc = phi i32
; BASE-NEXT: %guard = icmp ne ptr addrspace(3) %node.narrow, null
; BASE-NEXT: br i1 %guard, label %body, label %npe, !make.implicit !{{[0-9]+}}
; BASE: body:
; BASE-NEXT: %node = addrspacecast ptr addrspace(3) %node.narrow to ptr addrspace(1)
; BASE-NEXT: %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
entry:
  %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
  br label %loop
loop:
  %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
  %guard = icmp ne ptr addrspace(1) %node, null
  br i1 %guard, label %body, label %npe, !make.implicit !4
npe:
  ret i32 -1
body:
  %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
  %value = load i32, ptr addrspace(1) %value.ptr
  %sum = add i32 %acc, %value
  %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
  %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  %again = icmp ne ptr addrspace(3) %next, null
  br i1 %again, label %latch, label %exit
latch:
  br label %loop
exit:
  ret i32 %sum
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
; A record without the heap-base flag, one with a heap base register, and
; a malformed one that no compilation writes.
!java-method-compilation = !{!1}
!1 = !{i1 true}
!2 = !{i1 true, i1 false}
!3 = !{i1 true, i64 0}
!4 = !{}
; COMMON: ![[WEIGHTS]] = !{!"branch_weights", i32 9, i32 1}
!8 = !{!"branch_weights", i32 9, i32 1}
