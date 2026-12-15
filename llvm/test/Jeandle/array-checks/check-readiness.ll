; RUN: opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output %s 2>&1 | FileCheck %s
; RUN: opt -passes=jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -disable-output %s 2>&1 | FileCheck %s --check-prefix=DISABLED --allow-empty
; RUN: opt -passes=no-op-function -S %s -o %t.before
; RUN: opt -passes=jeandle-check-readiness -jeandle-check-readiness -S %s -o %t.after
; RUN: diff %t.before %t.after
; RUN: opt -passes=jeandle-check-optimization -jeandle-check-readiness -verify-each -S %s | FileCheck %s --check-prefix=INVENTORY
; RUN: opt -passes='function(jeandle-check-optimization,dce,jeandle-check-readiness)' -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output %s 2>&1 | FileCheck %s --check-prefix=SNAPSHOT
; SNAPSHOT: min_bound: loop main: structural=Pass (single-latch-affine), elimination=Pass (current-access-proofs)
; INVENTORY: define void @min_bound({{.*}} !jeandle.check.provenance !{{[0-9]+}} !jeandle.check.outcomes !{{[0-9]+}}
; INVENTORY: !{!"array-access", !"unproven-snapshot"
; DISABLED-NOT: readiness
;
; The main loop terminates at an entry-computed minimum. The checked post
; retains the remaining Java iterations and the first failing access.
; CHECK: min_bound: loop main: structural=Pass (single-latch-affine), elimination=Pass (current-access-proofs)
; CHECK-SAME: exit-dispatch-comparisons=1, checked-post-loops=1
; CHECK: min_bound: loop post: structural=Fail (non-latch-exit), elimination=Fail (in-loop-check)
; CHECK: latch_conjunction: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (latch-dependency-unknown)
; CHECK: unknown_origin: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (check-provenance-unknown)
; CHECK: bad_range: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (access-range-unknown)
; CHECK: repeated_length: loop loop: structural=Pass (single-latch-affine), elimination=Fail (in-loop-length)

; CHECK: independent_obstacles: loop loop: structural=Pass (single-latch-affine), elimination=Pass (current-access-proofs); polls=1, atomics=1, barriers=1
; CHECK: hidden_offset: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (access-range-unknown)
; CHECK: missing_length: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (access-range-unknown)
; CHECK: frontend_address: loop loop: structural=Pass (single-latch-affine), elimination=Pass (current-access-proofs)

; CHECK: widened_index: loop loop: structural=Pass (single-latch-affine), elimination=Pass (current-access-proofs)
; CHECK: widened_bad: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (access-range-unknown)
; CHECK: lost_inventory: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (check-provenance-unknown)
; CHECK: wrong_receiver: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (access-range-unknown)
; CHECK: unproven_length: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (access-range-unknown)
; CHECK: unordered_length: loop loop: structural=Pass (single-latch-affine), elimination=Pass (current-access-proofs)
; CHECK: oversized_access: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (access-range-unknown)
; CHECK: throwing_body: loop loop: structural=Fail (throwing-or-deopt-call), elimination=Pass (current-access-proofs)
; CHECK: heap_global_origin_lost: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (check-provenance-unknown)
; CHECK: select_latch_check: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (latch-dependency-unknown)
; CHECK: unknown_masked_memory: loop loop: structural=Unknown (unmodeled-memory-intrinsic), elimination=Unknown (unmodeled-memory-intrinsic)

declare noundef i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(read)
declare void @can_throw()
declare i32 @llvm.umin.i32(i32, i32)
declare void @fail() noreturn nounwind

define void @min_bound(ptr noundef nonnull %a, i32 noundef %n, ptr addrspace(1) noundef nonnull %other) {
entry:
  %unused = call i32 @jeandle.arraylength(ptr addrspace(1) %other)
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %bound = call i32 @llvm.umin.i32(i32 %n, i32 %len)
  %enter = icmp ult i32 0, %bound
  br i1 %enter, label %main, label %dispatch
main:
  %i = phi i32 [ 0, %entry ], [ %next, %main ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %bound
  br i1 %again, label %main, label %dispatch
dispatch:
  %more = icmp ult i32 %bound, %n
  br i1 %more, label %post, label %exit
post:
  %j = phi i32 [ %bound, %dispatch ], [ %jn, %post.body ]
  %safe = icmp ult i32 %j, %len, !jeandle.range.check !3
  br i1 %safe, label %post.body, label %bad, !jeandle.range.check !3
post.body:
  %jx = zext i32 %j to i64
  %q = getelementptr i32, ptr %data, i64 %jx
  store i32 2, ptr %q, !jeandle.array.access !3
  %jn = add i32 %j, 1
  %remaining = icmp ult i32 %jn, %n
  br i1 %remaining, label %post, label %exit
bad:
  call void @fail()
  unreachable
exit:
  ret void
}

define void @latch_conjunction(ptr noundef nonnull %a, i32 noundef %n) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %enter = icmp ult i32 0, %n
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]

  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %n
  %safe = icmp ult i32 %next, %len
  %both = and i1 %again, %safe
  br i1 %both, label %loop, label %exit
exit:
  ret void
}

define void @unknown_origin(ptr noundef nonnull %a, i32 noundef %n) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %enter = icmp ult i32 0, %n
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]

  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 1, ptr %p
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %n

  br i1 %again, label %loop, label %exit
exit:
  ret void
}

define void @bad_range(ptr noundef nonnull %a, i32 noundef %n) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %enter = icmp ult i32 0, %n
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]

  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %n

  br i1 %again, label %loop, label %exit
exit:
  ret void
}

define void @repeated_length(ptr noundef nonnull %a, i32 noundef %n) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16

  %enter = icmp ult i32 0, %n
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %n

  br i1 %again, label %loop, label %exit
exit:
  ret void
}

@counter = global i32 0
declare void @jeandle.safepoint_poll() nounwind

define void @independent_obstacles(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  call void @jeandle.safepoint_poll()
  %old = atomicrmw add ptr @counter, i32 1 monotonic
  fence seq_cst
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @hidden_offset(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %inner = getelementptr i32, ptr %data, i64 %ix
  %p = getelementptr i32, ptr %inner, i32 0
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @missing_length(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !noundef !1, !range !2
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @frontend_address(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %base, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @widened_index(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %wide = zext i32 %len to i64
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %ix = phi i64 [ 0, %entry ], [ %next, %loop ]
  %p = getelementptr i32, ptr %base, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i64 %ix, 1
  %again = icmp ult i64 %next, %wide
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @widened_bad(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %wide = zext i32 %len to i64
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %ix = phi i64 [ -1, %entry ], [ %next, %loop ]
  %p = getelementptr i32, ptr %base, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i64 %ix, 1
  %again = icmp ult i64 %next, %wide
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @lost_inventory(ptr noundef nonnull %a) !jeandle.check.provenance !4 {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %base, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @wrong_receiver(ptr noundef nonnull %a, ptr noundef nonnull %b) {
entry:
  %lp = getelementptr i8, ptr %b, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %base, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @unproven_length(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %base, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @unordered_length(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load atomic i32, ptr %lp unordered, align 4, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %base, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @oversized_access(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %base, i64 %ix
  store i64 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
define void @throwing_body(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %base, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  call void @can_throw()
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

@heap_word = addrspace(1) global i32 0
define void @heap_global_origin_lost(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %base = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %base, i64 %ix
  %opaque = load i32, ptr addrspace(1) @heap_word
  store i32 %opaque, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

!0 = !{i32 -1}
!1 = !{}
!2 = !{i32 0, i32 2147483648}
!3 = !{i32 17}

!4 = !{!"incomplete-inventory"}

declare <4 x i32> @llvm.masked.load.v4i32.p0(ptr, i32 immarg, <4 x i1>, <4 x i32>)

define void @select_latch_check(ptr noundef nonnull %a, i32 noundef %n, ptr noundef %other) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !5

  %safeentry = icmp ule i32 %n, %len
  br i1 %safeentry, label %pre, label %exit
pre:
  %enter = icmp ult i32 0, %n
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %pre ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i32 0
  store i32 1, ptr %p, !jeandle.array.access !6
  %next = add nuw i32 %i, 1
  %inbounds = icmp ult i32 %next, %len
  %selected = select i1 %inbounds, i32 %next, i32 %n
  %both = icmp ult i32 %selected, %n
  br i1 %both, label %loop, label %exit
exit:
  ret void
}

define void @unknown_masked_memory(ptr noundef nonnull %a, i32 noundef %n, ptr noundef %other) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !5

  %safeentry = icmp ule i32 %n, %len
  br i1 %safeentry, label %pre, label %exit
pre:
  %enter = icmp ult i32 0, %n
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %pre ], [ %next, %loop ]

  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i32 0
  store i32 1, ptr %p, !jeandle.array.access !6
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %n
  %offset = mul i32 %i, %i
  %q = getelementptr i32, ptr %other, i32 %offset
  %v = call <4 x i32> @llvm.masked.load.v4i32.p0(ptr %q, i32 4, <4 x i1> <i1 true, i1 true, i1 true, i1 true>, <4 x i32> zeroinitializer)
  %lane = extractelement <4 x i32> %v, i32 0
  store i32 %lane, ptr %p, !jeandle.array.access !6
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

!5 = !{i32 1, i32 2147483647}
!6 = !{i32 7}

; A rewritten branch can retain its old marker when the surviving comparison
; only chooses the value stored.
; CHECK: length_business_branch: loop loop: structural=Pass (single-latch-affine), elimination=Pass (current-access-proofs)
define void @length_business_branch(ptr noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %data = getelementptr i8, ptr %a, i64 16
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %store ]
  %half = lshr i32 %len, 1
  %islast = icmp ult i32 %i, %half
  br i1 %islast, label %rare, label %store, !jeandle.range.check !3
rare:
  br label %store
store:
  %value = phi i32 [ 1, %rare ], [ 2, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 %value, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

; This source branch exits the loop to perform Java work. An independently
; folded failing access after that work does not turn the branch into a check.
; CHECK: business_then_deopt: loop loop: structural=Fail (non-latch-exit), elimination=Unknown (check-provenance-unknown)
declare void @effect(i32)
declare void @llvm.experimental.deoptimize.isVoid(...)
define void @business_then_deopt(ptr noundef nonnull %a, i32 noundef %break_at) {
entry:
  %lp = getelementptr i8, ptr %a, i64 12
  %len = load i32, ptr %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %data = getelementptr i8, ptr %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %room = sub i32 %len, %i
  %keep = icmp ult i32 %break_at, %room
  br i1 %keep, label %body, label %other
body:
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr %data, i64 %ix
  store i32 1, ptr %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len
  br i1 %again, label %loop, label %exit
other:
  call void @effect(i32 %break_at)
  call void (...) @llvm.experimental.deoptimize.isVoid(i32 -26) ["deopt"(i32 %break_at)]
  ret void
exit:
  ret void
}

; Here the only backedge is the source array check. A simple latch compare
; controls the loop precisely because failure throws.
; CHECK: throwing_latch: loop loop: structural=Pass (single-latch-affine), elimination=Fail (in-loop-check)
define void @throwing_latch(i32 noundef %len) {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add nuw i32 %i, 1
  %ok = icmp ult i32 %next, %len, !jeandle.range.check !3
  br i1 %ok, label %loop, label %fail, !jeandle.range.check !3
fail:
  call void (...) @llvm.experimental.deoptimize.isVoid(i32 -26) ["deopt"(i32 %next)]
  ret void
}
