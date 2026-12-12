; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -verify-each -passes='partial-escape-iterative' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s
; RUN: opt -S -passes='require<partial-escape-analysis>' -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=INPUT
; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-pea-loop-fixpoint-max-iters=1 -jeandle-vm-callback-log=%S/Inputs/pea-atomic.cblog %s | FileCheck %s --check-prefix=FALLBACK

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@instanceOopDesc.base_offset_in_bytes = constant i32 12
@VMOptions.UseCompressedOops = constant i1 true

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare void @safepoint()
declare void @sink(ptr addrspace(1))

; Both projections must describe the current iteration's pre-update field.
; The exit also covers zero iterations, preserving the initial field value.
; INPUT-LABEL: @carried(
; INPUT: store i32 %initial
; INPUT: cmpxchg
; CHECK-LABEL: @carried(
; CHECK-NOT: @jeandle.new_instance
; CHECK: phi i32
; CHECK: phi i32
; CHECK: icmp eq i32
; CHECK: select i1
; CHECK-NOT: cmpxchg
; CHECK: ret i32
; FALLBACK-LABEL: @carried(
; FALLBACK: @jeandle.new_instance
; FALLBACK: cmpxchg
; FALLBACK-NOT: pea.cas.
; FALLBACK: ret i32
define i32 @carried(i32 %limit, i32 %initial, i32 %expected) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 %initial, ptr addrspace(1) %p, align 4
  br label %header
header:
  %i = phi i32 [0, %entry], [%next, %body]
  %sum = phi i32 [0, %entry], [%sum.next, %body]
  %more = icmp ult i32 %i, %limit
  br i1 %more, label %body, label %exit
body:
  %pair = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %i seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  %ok = extractvalue {i32, i1} %pair, 1
  %bonus = select i1 %ok, i32 13, i32 29
  %part = add i32 %old, %bonus
  %sum.next = add i32 %sum, %part
  %next = add i32 %i, 1
  br label %header
exit:
  %value = load i32, ptr addrspace(1) %p, align 4
  %result = add i32 %value, %sum
  ret i32 %result
}

; Two distinct sites update the same field through an in-loop merge.
; INPUT-LABEL: @branched(
; INPUT: cmpxchg
; INPUT: cmpxchg
; CHECK-LABEL: @branched(
; CHECK-NOT: @jeandle.new_instance
; CHECK: phi i32
; CHECK: icmp eq i32
; CHECK: select i1
; CHECK: icmp eq i32
; CHECK: select i1
; CHECK-NOT: cmpxchg
; CHECK: ret i32
define i32 @branched(i32 %limit, i32 %expected, i1 %choose) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %header
header:
  %i = phi i32 [0, %entry], [%next, %latch]
  %more = icmp ult i32 %i, %limit
  br i1 %more, label %body, label %exit
body:
  br i1 %choose, label %left, label %right
left:
  %a = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %i acq_rel acquire, align 4
  br label %latch
right:
  %b = cmpxchg weak ptr addrspace(1) %p, i32 %i, i32 %expected release monotonic, align 4
  br label %latch
latch:
  %next = add i32 %i, 1
  br label %header
exit:
  %value = load i32, ptr addrspace(1) %p, align 4
  ret i32 %value
}

; Inner-loop expression shells and their field PHIs survive outer retries.
; INPUT-LABEL: @nested(
; INPUT: cmpxchg
; CHECK-LABEL: @nested(
; CHECK-NOT: @jeandle.new_instance
; CHECK: phi i32
; CHECK: phi i32
; CHECK: icmp eq i32
; CHECK: select i1
; CHECK-NOT: cmpxchg
; CHECK: ret i32
define i32 @nested(i32 %outer.limit, i32 %inner.limit, i32 %expected) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %outer
outer:
  %i = phi i32 [0, %entry], [%i.next, %outer.latch]
  %outer.more = icmp ult i32 %i, %outer.limit
  br i1 %outer.more, label %inner.preheader, label %exit
inner.preheader:
  br label %inner
inner:
  %j = phi i32 [0, %inner.preheader], [%j.next, %inner.body]
  %inner.more = icmp ult i32 %j, %inner.limit
  br i1 %inner.more, label %inner.body, label %outer.latch
inner.body:
  %update = add i32 %i, %j
  %pair = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %update seq_cst seq_cst, align 4
  %j.next = add i32 %j, 1
  br label %inner
outer.latch:
  %i.next = add i32 %i, 1
  br label %outer
exit:
  %value = load i32, ptr addrspace(1) %p, align 4
  ret i32 %value
}

; A witness from the first loop feeds a second loop and its final deopt state.
; INPUT-LABEL: @sequential_deopt(
; INPUT: cmpxchg
; INPUT: cmpxchg
; CHECK-LABEL: @sequential_deopt(
; CHECK-NOT: @jeandle.new_instance
; CHECK: icmp eq i32
; CHECK: select i1
; CHECK: icmp eq i32
; CHECK: select i1
; CHECK-NOT: cmpxchg
; CHECK: call void @safepoint() [ "deopt"(
; CHECK: ret i32
define i32 @sequential_deopt(i32 %limit, i32 %expected) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %first
first:
  %i = phi i32 [0, %entry], [%i.next, %first]
  %pair = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %i seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  %i.next = add i32 %i, 1
  %first.more = icmp ult i32 %i.next, %limit
  br i1 %first.more, label %first, label %middle
middle:
  br label %second
second:
  %j = phi i32 [0, %middle], [%j.next, %second]
  %pair2 = cmpxchg ptr addrspace(1) %p, i32 %old, i32 %j seq_cst seq_cst, align 4
  %j.next = add i32 %j, 1
  %second.more = icmp ult i32 %j.next, %limit
  br i1 %second.more, label %second, label %exit
exit:
  %value = load i32, ptr addrspace(1) %p, align 4
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  ret i32 %value
}

; Compressed scalar references use semantic AS1 field PHIs and casts, even
; when the initial narrow update was known to succeed on the first traversal.
; INPUT-LABEL: @narrow_loop(
; INPUT: cmpxchg
; CHECK-LABEL: @narrow_loop(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: phi ptr addrspace(1)
; CHECK: addrspacecast ptr addrspace(3) %expected to ptr addrspace(1)
; CHECK: icmp eq ptr addrspace(1)
; CHECK: select i1
; CHECK-NOT: cmpxchg
; CHECK: store atomic ptr addrspace(3)
; CHECK: call void @sink(ptr addrspace(1) %o)
; CHECK: ret ptr addrspace(3)
define ptr addrspace(3) @narrow_loop(i32 %limit, ptr addrspace(3) %expected, ptr addrspace(3) %update) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %expected, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %pair, 0
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  call void @sink(ptr addrspace(1) %o)
  ret ptr addrspace(3) %old
}

; A known first-visit success becomes dynamic after the backedge is merged.
; Its narrow update cast must retain the same identity across that transition.
; INPUT-LABEL: @narrow_null_transition(
; INPUT: cmpxchg
; CHECK-LABEL: @narrow_null_transition(
; CHECK-NOT: @jeandle.new_instance
; CHECK: phi ptr addrspace(1)
; CHECK: addrspacecast ptr addrspace(3) %update to ptr addrspace(1)
; CHECK: icmp eq ptr addrspace(1)
; CHECK: select i1
; CHECK-NOT: cmpxchg
; CHECK: ret ptr addrspace(3)
define ptr addrspace(3) @narrow_null_transition(i32 %limit, ptr addrspace(3) %update) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) null, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %pair, 0
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret ptr addrspace(3) %old
}

; An outer retry revisits both inner loops. The first loop's witness is
; narrowed for its projection and supplies the next loop's expected operand.
; A narrow store also creates a traversal-local semantic cast consumed by the
; second site's stable expression: rollback must detach it before deletion.
; INPUT-LABEL: @nested_sequential_narrow(
; INPUT: cmpxchg
; INPUT: extractvalue { ptr addrspace(3), i1 }
; INPUT: store ptr addrspace(3) %seed
; INPUT: cmpxchg
; CHECK-LABEL: @nested_sequential_narrow(
; CHECK-NOT: @jeandle.new_instance
; CHECK: phi ptr addrspace(1)
; CHECK: icmp eq ptr addrspace(1)
; CHECK: select i1
; CHECK: addrspacecast ptr addrspace(3) %seed to ptr addrspace(1)
; CHECK: icmp eq ptr addrspace(1)
; CHECK: select i1
; CHECK-NOT: cmpxchg
; CHECK: call void @safepoint() [ "deopt"(
; CHECK: ret ptr addrspace(3)
define ptr addrspace(3) @nested_sequential_narrow(i32 %outer.limit, i32 %inner.limit, ptr addrspace(3) %seed, ptr addrspace(3) %expected, ptr addrspace(3) %update) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  %q = getelementptr i8, ptr addrspace(1) %o, i64 16
  br label %outer
outer:
  %i = phi i32 [0, %entry], [%i.next, %outer.latch]
  br label %first.preheader
first.preheader:
  br label %first
first:
  %j = phi i32 [0, %first.preheader], [%j.next, %first]
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(3) %expected, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %pair, 0
  %j.next = add i32 %j, 1
  %first.more = icmp ult i32 %j.next, %inner.limit
  br i1 %first.more, label %first, label %second.preheader
second.preheader:
  br label %second
second:
  %k = phi i32 [0, %second.preheader], [%k.next, %second]
  store ptr addrspace(3) %seed, ptr addrspace(1) %q, align 4
  %pair2 = cmpxchg ptr addrspace(1) %q, ptr addrspace(3) %old, ptr addrspace(3) %update seq_cst seq_cst, align 4
  %k.next = add i32 %k, 1
  %second.more = icmp ult i32 %k.next, %inner.limit
  br i1 %second.more, label %second, label %outer.latch
outer.latch:
  %i.next = add i32 %i, 1
  %outer.more = icmp ult i32 %i.next, %outer.limit
  br i1 %outer.more, label %outer, label %exit
exit:
  call void @safepoint() [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ]
  %value = load ptr addrspace(3), ptr addrspace(1) %q, align 4
  ret ptr addrspace(3) %value
}

; A rejected owner restores the original reaching store and atomic operation.
; INPUT-LABEL: @late_rejection(
; INPUT: cmpxchg
; CHECK-LABEL: @late_rejection(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store i32 7
; CHECK: cmpxchg
; CHECK: @jeandle.monitorexit_with_lightweight_lock
; CHECK: ret i32
define i32 @late_rejection(i32 %limit, i32 %expected, ptr addrspace(1) %held, ptr %lock) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23457 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 7, ptr addrspace(1) %p, align 4
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %pair = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %i seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1) %held, ptr %lock)
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1) %o, ptr %lock)
  ret i32 %old
}

; Materialization after a dynamic update replays that update in its own
; iteration. Later iterations use the real field and retain their atomics.
; INPUT-LABEL: @in_loop_publication(
; INPUT: cmpxchg
; INPUT: @sink
; CHECK-LABEL: @in_loop_publication(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store atomic i32 7
; CHECK: cmpxchg
; CHECK: call void @sink(ptr addrspace(1) %o)
; CHECK: ret i32
define i32 @in_loop_publication(i32 %limit, i32 %expected) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store i32 7, ptr addrspace(1) %p, align 4
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %pair = cmpxchg ptr addrspace(1) %p, i32 %expected, i32 %i seq_cst seq_cst, align 4
  %old = extractvalue {i32, i1} %pair, 0
  call void @sink(ptr addrspace(1) %o)
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %old
}

; A conditional choice of virtual identity remains conservative in a loop.
; INPUT-LABEL: @virtual_update(
; INPUT: cmpxchg
; CHECK-LABEL: @virtual_update(
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %child = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: cmpxchg
; CHECK: ret i1 %ok
define i1 @virtual_update(i32 %limit, ptr addrspace(1) %expected) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %child = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 23456 to ptr), i32 24, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %o, i64 16
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %pair = cmpxchg ptr addrspace(1) %p, ptr addrspace(1) %expected, ptr addrspace(1) %child seq_cst seq_cst, align 8
  %ok = extractvalue {ptr addrspace(1), i1} %pair, 1
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  ret i1 %ok
}

!java-method-compilation = !{}
