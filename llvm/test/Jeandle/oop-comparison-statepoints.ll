; RUN: opt -passes='jeandle-oop-comparisons,expand-narrow-oop-cast,rewrite-statepoints-for-gc,function(jeandle-narrow-oop-marker)' -verify-each -S %s | FileCheck %s --check-prefixes=CHECK,ZERO
; RUN: sed -e '/^  uselistorder/d' -e '/^attributes /s/ "use-compressed-oops"//' -e 's/^!java-method-compilation = !{}/!java-method-compilation = !{!3}/' %s | opt -passes='jeandle-oop-comparisons,expand-narrow-oop-cast,rewrite-statepoints-for-gc,function(jeandle-narrow-oop-marker)' -verify-each -S | FileCheck %s --check-prefixes=CHECK,ZERO
; RUN: sed 's/^!java-method-compilation = !{}/!java-method-compilation = !{!4}/' %s | opt -passes='jeandle-oop-comparisons,expand-narrow-oop-cast,rewrite-statepoints-for-gc,function(jeandle-narrow-oop-marker)' -verify-each -S | FileCheck %s --check-prefixes=CHECK,BASE

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare void @poll()
declare void @observe(ptr addrspace(1))
declare void @leaf(ptr addrspace(1)) "gc-leaf-function"
declare hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3)) nounwind "gc-leaf-function" "lower-phase"="9"

; The decode moves to the non-null successor, which the profile takes for
; the rare path. Its narrow input, read before the safepoint, is the only
; root in the outgoing reference.
define ptr addrspace(1) @before(ptr addrspace(3) noundef %n) #0 gc "hotspotgc" {
; CHECK-LABEL: @before(
; CHECK-SAME: #[[ATTR:[0-9]+]] gc "hotspotgc"
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(3) %n)
; CHECK-SAME: i64 458768, ptr addrspace(3) %n
; CHECK: [[N:%.*]] = call coldcc ptr addrspace(3) @llvm.experimental.gc.relocate
; CHECK: %zero = icmp eq ptr addrspace(3) [[N]], null
; CHECK: live:
; CHECK: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) [[N]])
; CHECK-NEXT: ret ptr addrspace(1) [[W]]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  call void @poll()
  %zero = icmp eq ptr addrspace(1) %w, null
  br i1 %zero, label %exit, label %live, !prof !2
live:
  ret ptr addrspace(1) %w
exit:
  ret ptr addrspace(1) null
}

; The retained Java frame-state slot and return value both use the wide oop.
define ptr addrspace(1) @after(ptr addrspace(3) noundef %n) #0 gc "hotspotgc" {
; CHECK-LABEL: @after(
; CHECK: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n)
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) [[W]])
; CHECK-SAME: "gc-live"(ptr addrspace(1) [[W]])
; CHECK: [[R:%.*]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate
; CHECK: ret ptr addrspace(1) [[R]]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  call void @poll() [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w) ]
  ret ptr addrspace(1) %w
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
!java-method-compilation = !{}
!1 = !{!"branch_weights", i32 1, i32 9}
!2 = !{!"branch_weights", i32 9, i32 1}
!3 = !{i1 true}
!4 = !{i1 true, i1 false}

; The poll has a bypass. The load at the join keeps the decoded reference
; live across the poll, so the frame state can share its single root.
define i32 @poll_on_one_arm(ptr addrspace(3) %n, i1 %stop) #0 gc "hotspotgc" {
; CHECK-LABEL: @poll_on_one_arm(
; CHECK: %test = icmp ne ptr addrspace(3) %n, null
; CHECK: read:
; CHECK-NEXT: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n)
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) [[W]])
; CHECK-SAME: "gc-live"(ptr addrspace(1) [[W]])
; CHECK-NEXT: [[R:%.*]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1
; CHECK: join:
; CHECK-NEXT: [[P:%.*]] = phi ptr addrspace(1) {{.*}}[[R]]
; CHECK-NEXT: %v = load i32, ptr addrspace(1) [[P]]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %zero, !prof !1
read:
  br i1 %stop, label %slow, label %join
slow:
  call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
  br label %join
join:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
zero:
  ret i32 0
}

; The decode before the loop also feeds the load on the next iteration.
; Keep that same relocated wide reference in the Java frame-state slot.
define i32 @poll_backedge(ptr addrspace(3) %n) #0 gc "hotspotgc" {
; CHECK-LABEL: @poll_backedge(
; CHECK: %test = icmp ne ptr addrspace(3) %n, null
; CHECK: read:
; CHECK-NEXT: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n)
; CHECK: loop:
; CHECK-NEXT: [[P:%.*]] = phi ptr addrspace(1) [ [[W]], %read ], [ [[R:%.*]], %loop ]
; CHECK-NEXT: %v = load volatile i32, ptr addrspace(1) [[P]]
; CHECK-NEXT: @llvm.experimental.gc.statepoint
; CHECK-SAME: "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) [[P]])
; CHECK-SAME: "gc-live"(ptr addrspace(1) [[P]])
; CHECK-NEXT: [[R]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %zero, !prof !1
read:
  br label %loop
loop:
  %v = load volatile i32, ptr addrspace(1) %w
  call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w) ]
  %more = icmp sgt i32 %v, 0
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %v
zero:
  ret i32 0
}

; The first call needs %w after relocation. Folding the comparison would
; keep %a alive as a third root for the same two objects.
define i1 @wide_after_call(ptr addrspace(3) %a, ptr addrspace(3) %b) #0 gc "hotspotgc" {
; CHECK-LABEL: @wide_after_call(
; CHECK: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %a)
; CHECK-NEXT: [[X:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %b)
; CHECK-NEXT: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(1) [[W]], ptr addrspace(1) [[X]])
; CHECK-NEXT: [[WR:%.*]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1
; CHECK-NEXT: [[XR:%.*]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1
; CHECK-NEXT: %same = icmp eq ptr addrspace(1) [[WR]], [[XR]]
; CHECK-NEXT: @llvm.experimental.gc.statepoint{{.*}}ptr addrspace(1) [[WR]]
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  call void @observe(ptr addrspace(1) %w)
  ret i1 %same
}

; Statepoint rewriting also reports a wide call argument with no later use.
define i1 @argument_only(ptr addrspace(3) %a, ptr addrspace(3) %b) #0 gc "hotspotgc" {
; CHECK-LABEL: @argument_only(
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(1) {{%[0-9]+}}, ptr addrspace(1) {{%[0-9]+}})
; CHECK: %same = icmp eq ptr addrspace(1)
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  ret i1 %same
}

; The narrow input is already live for the store, so folding adds no root.
define i1 @narrow_live(ptr addrspace(3) %a, ptr addrspace(3) %b, ptr %out) #0 gc "hotspotgc" {
; CHECK-LABEL: @narrow_live(
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"({{.*}}ptr addrspace(3) %a
; CHECK: %same = icmp eq ptr addrspace(3) [[AR:%.*]], {{%.*}}
; CHECK-NEXT: store ptr addrspace(3) [[AR]]
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  store ptr addrspace(3) %a, ptr %out
  call void @observe(ptr addrspace(1) %w)
  ret i1 %same
}

; The later comparison needs both operands wide. Its first operand also
; serves the earlier comparison, so neither test needs a narrow root.
define i1 @mixed(ptr addrspace(3) %a, ptr addrspace(3) %b, ptr addrspace(3) %c) #0 gc "hotspotgc" {
; CHECK-LABEL: @mixed(
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(1) {{%[0-9]+}}, ptr addrspace(1) {{%[0-9]+}}, ptr addrspace(1) {{%[0-9]+}})
; CHECK: %cmp0 = icmp eq ptr addrspace(1) [[WR:%.*]], {{%.*}}
; CHECK-NEXT: %cmp1 = icmp eq ptr addrspace(1) [[WR]], {{%.*}}
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %y = addrspacecast ptr addrspace(3) %c to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %x)
  %cmp0 = icmp eq ptr addrspace(1) %w, %y
  %cmp1 = icmp eq ptr addrspace(1) %w, %x
  %result = or i1 %cmp0, %cmp1
  ret i1 %result
}

; A leaf cannot relocate the reference.
define i1 @leaf_call(ptr addrspace(3) %a, ptr addrspace(3) %b) #0 gc "hotspotgc" {
; CHECK-LABEL: @leaf_call(
; CHECK: call void @leaf(ptr addrspace(1) [[W:%.*]])
; CHECK-NEXT: %same = icmp eq ptr addrspace(3) %a, %b
; CHECK-NEXT: call void @leaf(ptr addrspace(1) [[W]])
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  call void @leaf(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  call void @leaf(ptr addrspace(1) %w)
  ret i1 %same
}

; The Java slot shares the narrow root that the comparison keeps across the
; poll.
define i1 @two_reads(ptr addrspace(1) %slot) #0 gc "hotspotgc" {
; CHECK-LABEL: @two_reads(
; CHECK: [[N:%.*]] = load atomic ptr addrspace(3)
; CHECK-NOT: addrspacecast
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(3) [[N]], ptr addrspace(1) %slot)
; CHECK-SAME: "deopt"(i64 0, i32 1, i32 1, i64 16, ptr addrspace(3) [[N]], i64 458768, ptr addrspace(3) [[N]])
; CHECK: [[R:%.*]] = call coldcc ptr addrspace(3) @llvm.experimental.gc.relocate
; CHECK: [[M:%.*]] = load atomic ptr addrspace(3)
; CHECK-NEXT: %same = icmp eq ptr addrspace(3) [[R]], [[M]]
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot acquire, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  call void @poll() [ "deopt"(i64 0, i32 1, i32 1, i64 12, ptr addrspace(1) %w) ]
  %m = load atomic ptr addrspace(3), ptr addrspace(1) %slot seq_cst, align 4
  %other = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  %same = icmp eq ptr addrspace(1) %w, %other
  ret i1 %same
}

; Locals in the root and expression stack slots in the inlinee may name the
; same two values.
define i1 @two_frames(ptr addrspace(3) noundef %a, ptr addrspace(3) noundef %b) #0 gc "hotspotgc" {
; CHECK-LABEL: @two_frames(
; CHECK-NOT: addrspacecast
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(3) %a, ptr addrspace(3) %b)
; CHECK-SAME: "deopt"(i64 0, i32 3, i32 3, i64 16, ptr addrspace(3) %a, i64 4294967312, ptr addrspace(3) %b, i64 393233, i64 42, i64 0, i32 9, i32 9, i64 65552, ptr addrspace(3) %a, i64 4295032848, ptr addrspace(3) %b,
; CHECK: icmp eq ptr addrspace(3)
  %x = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %y = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  call void @poll() [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %x, i64 4294967308, ptr addrspace(1) %y, i64 393233, i64 42, i64 0, i32 9, i32 9, i64 65548, ptr addrspace(1) %x, i64 4295032844, ptr addrspace(1) %y) ]
  %same = icmp eq ptr addrspace(1) %x, %y
  ret i1 %same
}

; The loop variable of a list walk whose exit the profile takes for the
; likely path is merged in the narrow form. The body decodes it on the
; non-null path, and the next node crosses the poll in the narrow form on
; its way to the backedge.
define i32 @walk(ptr addrspace(3) %head) #0 gc "hotspotgc" {
; CHECK-LABEL: @walk(
; CHECK-NOT: addrspacecast
; CHECK: entry:
; CHECK-NEXT: br label %loop
; CHECK: loop:
; CHECK-NEXT: [[P:%.*]] = phi ptr addrspace(3) [ %head, %entry ], [ %next.relocated, %latch ]
; CHECK-NEXT: %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
; CHECK-NEXT: %again = icmp ne ptr addrspace(3) [[P]], null
; CHECK-NEXT: br i1 %again, label %body, label %exit
; CHECK: body:
; CHECK-NEXT: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) [[P]])
; CHECK-NEXT: %value.ptr = getelementptr i32, ptr addrspace(1) [[W]], i64 12
; CHECK: %next.ptr = getelementptr i8, ptr addrspace(1) [[W]], i64 16
; CHECK: latch:
; CHECK-NEXT: @llvm.experimental.gc.statepoint
; ZERO-SAME: "gc-live"(ptr addrspace(3) %next, ptr addrspace(3) %node.narrow)
; ZERO-SAME: "deopt"(i64 0, i32 1, i32 1, i64 16, ptr addrspace(3) [[P]], i64 458768, ptr addrspace(3) %node.narrow,
; BASE-SAME: "gc-live"(ptr addrspace(3) %next, ptr addrspace(1) [[W]])
; BASE-SAME: "deopt"(i64 0, i32 1, i32 1, i64 12, ptr addrspace(1) [[W]], i64 458768, ptr addrspace(3) %next)
; CHECK-NEXT: %next.relocated = call coldcc ptr addrspace(3) @llvm.experimental.gc.relocate.p3
; ZERO-NEXT: %node.narrow.relocated = call coldcc ptr addrspace(3) @llvm.experimental.gc.relocate.p3
; BASE-NEXT: call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1
; CHECK-NEXT: br label %loop
  entry:
    %head.wide = addrspacecast ptr addrspace(3) %head to ptr addrspace(1)
    br label %loop
  loop:
    %node = phi ptr addrspace(1) [ %head.wide, %entry ], [ %next.wide, %latch ]
    %acc = phi i32 [ 0, %entry ], [ %sum, %latch ]
    %again = icmp ne ptr addrspace(1) %node, null
    br i1 %again, label %body, label %exit, !prof !1
  body:
    %value.ptr = getelementptr i32, ptr addrspace(1) %node, i64 12
    %value = load i32, ptr addrspace(1) %value.ptr
    %sum = add i32 %acc, %value
    %next.ptr = getelementptr i8, ptr addrspace(1) %node, i64 16
    %next = load atomic ptr addrspace(3), ptr addrspace(1) %next.ptr unordered, align 4
    br label %latch
  latch:
    call void @poll() [ "deopt"(i64 0, i32 1, i32 1, i64 12, ptr addrspace(1) %node) ]
    %next.wide = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
    br label %loop
  exit:
    ret i32 %acc
}

; The same static call reads the previous iteration's relocated argument.
; Both frame slots can share the wide root, including on the backedge.
; Exercise both use-list orders in the two runs above.
define void @repeated_argument(ptr addrspace(3) %n, i1 %again) #0 gc "hotspotgc" {
; CHECK-LABEL: @repeated_argument(
; CHECK: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n)
; CHECK: loop:
; CHECK-NEXT: [[P:%.*]] = phi ptr addrspace(1) [ [[W]], %read ], [ [[R:%.*]], %loop ]
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) [[P]], i64 65548, ptr addrspace(1) [[P]])
; CHECK-SAME: "gc-live"(ptr addrspace(1) [[P]])
; CHECK-NEXT: [[R]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %exit, !prof !1
read:
  br label %loop
loop:
  call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %w, i64 65548, ptr addrspace(1) %w) ]
  br i1 %again, label %loop, label %exit
exit:
  ret void
  uselistorder ptr addrspace(1) %w, { 3, 2, 1, 0 }
}

; The tentative narrow select is rolled back because the leaf still
; requires a wide value. It cannot justify a new narrow root at observe.
define i1 @rolled_back_merge(ptr addrspace(3) %a, ptr addrspace(3) %b, i1 %c) #0 gc "hotspotgc" {
; CHECK-LABEL: @rolled_back_merge(
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(1) {{%[0-9]+}}, ptr addrspace(1) {{%[0-9]+}})
; CHECK: %same = icmp eq ptr addrspace(1)
  %w = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %x = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w)
  %same = icmp eq ptr addrspace(1) %w, %x
  %sel = select i1 %c, ptr addrspace(1) %w, ptr addrspace(1) null
  %nz = icmp ne ptr addrspace(1) %sel, null
  call void @leaf(ptr addrspace(1) %sel)
  %r = and i1 %nz, %same
  ret i1 %r
}
; CHECK: attributes #[[ATTR]] = { {{.*}}"use-compressed-oops"
