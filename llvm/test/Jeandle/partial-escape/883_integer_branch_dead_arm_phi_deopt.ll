; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-pea-iterations=1 -jeandle-vm-callback-log=%S/Inputs/883_integer_branch_dead_arm_phi_deopt.cblog %s | FileCheck %s

; The guard's integer field is a known constant, so the icmp feeding the branch
; folds and the escape arm is dead. The escape arm is where the merged values
; are computed (the comparison of the candidate's reference field against the
; guard and the candidate's own field), and the surviving safepoint's deopt
; bundle references the merged sum. The dead arm's incoming values must not be
; audited as live uses of the two NeverEscapes allocations: both allocations
; are eliminated, the escape call disappears with its arm, and the safepoint
; keeps the sum of the live arm's values.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc void @jeandle.register_finalizer_if_needed(ptr addrspace(1))
declare void @jeandle.dead_escape(ptr addrspace(1))
declare void @jeandle.safepoint_poll()
declare i32 @__gxx_personality_v0(...)

define i32 @test(i32 %value) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
; CHECK-LABEL: define i32 @test(
entry:
  %OrigPcSlot = alloca i64, align 8
  %guard = invoke hotspotcc noundef nonnull "java-klass"="5555" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5555 to ptr), i32 32, i1 false) [ "deopt"(i64 0, i32 0, i32 0, i64 10, i32 %value, i64 4294967395, i32 0, i64 8589934691, i32 0, i64 327695, ptr %OrigPcSlot) ]
      to label %ng unwind label %u
ng:
  %gval = getelementptr inbounds nuw i8, ptr addrspace(1) %guard, i64 12
  store atomic i32 0, ptr addrspace(1) %gval unordered, align 4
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
  br i1 %guard.zero, label %merge, label %escape
escape:
  invoke hotspotcc void @jeandle.dead_escape(ptr addrspace(1) %cand) [ "deopt"(i64 0, i32 31, i32 31, i64 99, i32 0, i64 4294967308, ptr addrspace(1) %guard, i64 8589934604, ptr addrspace(1) %cand, i64 327695, ptr %OrigPcSlot) ] to label %escape_normal unwind label %u
escape_normal:
  %.pre = load atomic i32, ptr addrspace(1) %cval unordered, align 4
  %.pre19 = load atomic ptr addrspace(1), ptr addrspace(1) %cright unordered, align 8
  %same.ref = icmp eq ptr addrspace(1) %.pre19, %guard
  %same.ref.z = zext i1 %same.ref to i32
  br label %merge
merge:
  %.not = phi i32 [ %same.ref.z, %escape_normal ], [ 1, %nc2 ]
  %val = phi i32 [ %.pre, %escape_normal ], [ %value, %nc2 ]
  %sum = add i32 %val, %.not
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i64 0, i32 52, i32 52, i64 99, i32 0, i64 4294967395, i32 0, i64 8589934691, i32 0, i64 65546, i32 %sum, i64 327695, ptr %OrigPcSlot) ]
  ret i32 %sum
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-NOT: jeandle.new_instance
; CHECK-NOT: dead_escape
; CHECK-NOT: icmp eq i32
; CHECK-NOT: store atomic
; CHECK-NOT: load atomic
; CHECK-NOT: poison
; CHECK: %sum = add i32 %value, 1
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"({{.*}}i32 %sum{{.*}})
; CHECK-NEXT: ret i32 %sum

!java-method-compilation = !{}
