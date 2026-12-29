; RUN: opt -S -jeandle-pea-iterations=1 -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/889_integer_branch_live_arm_phi_deopt.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; Twin of 883 with a live escape arm: the guard's integer field is a runtime
; value, so the comparison survives and both arms reach the merge. The
; merged reference is the candidate's field (the guard) on one arm and null
; on the other, and the surviving safepoint's deopt bundle references it
; through a PHI input over a LIVE edge. Unlike 883, nothing here may be
; skipped: the loads on the live arm are replaced, but a reference that
; reaches the deopt state must not resolve to an eliminated allocation, so
; the guard is materialized ahead of the merge on both predecessors and the
; deopt bundle keeps the real guard. The candidate itself stays virtual.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc void @jeandle.register_finalizer_if_needed(ptr addrspace(1))
declare void @jeandle.safepoint_poll()
declare i32 @__gxx_personality_v0(...)

define i32 @test(i32 %value) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
; The runtime comparison is not folded, and the live arm's loads are.
; TRACE-NOT: PEA: ReplaceLoad function=@test {{.*}}icmp eq i32
; TRACE: PEA: ReplaceLoad function=@test {{.*}}%.pre19 = load atomic ptr addrspace(1)
; TRACE: PEA: Materialize function=@test [VO=0]
; TRACE: PEA stats @test: NeverEscapes=1 PartiallyEscapes=1 AlwaysEscapes=0
; CHECK-LABEL: define i32 @test(
entry:
  %OrigPcSlot = alloca i64, align 8
  %guard = invoke hotspotcc noundef nonnull "java-klass"="5555" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5555 to ptr), i32 32, i1 false) [ "deopt"(i64 0, i32 0, i32 0, i64 10, i32 %value, i64 4294967395, i32 0, i64 8589934691, i32 0, i64 327695, ptr %OrigPcSlot) ]
      to label %ng unwind label %u
ng:
  %gval = getelementptr inbounds nuw i8, ptr addrspace(1) %guard, i64 12
  store atomic i32 %value, ptr addrspace(1) %gval unordered, align 4
  invoke hotspotcc void @jeandle.register_finalizer_if_needed(ptr addrspace(1) nonnull align 8 dereferenceable(32) %guard) to label %ng2 unwind label %u
ng2:
  %cand = invoke hotspotcc noundef nonnull "java-klass"="5555" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5555 to ptr), i32 32, i1 false) [ "deopt"(i64 0, i32 9, i32 9, i64 10, i32 %value, i64 4294967308, ptr addrspace(1) %guard, i64 8589934691, i32 0, i64 327695, ptr %OrigPcSlot) ]
      to label %nc unwind label %u
nc:
  %cval = getelementptr inbounds nuw i8, ptr addrspace(1) %cand, i64 12
  store atomic i32 %value, ptr addrspace(1) %cval unordered, align 4
  %cright = getelementptr inbounds nuw i8, ptr addrspace(1) %cand, i64 24
  store atomic ptr addrspace(1) %guard, ptr addrspace(1) %cright unordered, align 8
  invoke hotspotcc void @jeandle.register_finalizer_if_needed(ptr addrspace(1) nonnull align 8 dereferenceable(32) %cand) to label %nc2 unwind label %u
nc2:
  %gv = load atomic i32, ptr addrspace(1) %gval unordered, align 4
  %guard.zero = icmp eq i32 %gv, 0
  br i1 %guard.zero, label %merge, label %other
other:
  %.pre = load atomic i32, ptr addrspace(1) %cval unordered, align 4
  %.pre19 = load atomic ptr addrspace(1), ptr addrspace(1) %cright unordered, align 8
  br label %merge
merge:
  %ref = phi ptr addrspace(1) [ %.pre19, %other ], [ null, %nc2 ]
  %val = phi i32 [ %.pre, %other ], [ %value, %nc2 ]
  %sum = add i32 %val, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 0, i32 52, i32 52, i64 10, i32 %sum, i64 4294967308, ptr addrspace(1) %ref, i64 327695, ptr %OrigPcSlot) ]
  ret i32 %sum
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; The guard stays real and the candidate is the only allocation eliminated.
; CHECK-DAG: %guard = {{call|invoke}} hotspotcc{{.*}}@jeandle.new_instance
; CHECK-NOT: @jeandle.new_instance
; CHECK: icmp eq i32 %value, 0
; CHECK: %ref = phi ptr addrspace(1) [ %guard, %other ], [ null, %{{[A-Za-z0-9._]+}} ]
; CHECK: %sum = add i32 %value, 1
; CHECK-NOT: poison
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"({{.*}}ptr addrspace(1) %ref{{.*}})
; CHECK-NEXT: ret i32 %sum

!java-method-compilation = !{}
