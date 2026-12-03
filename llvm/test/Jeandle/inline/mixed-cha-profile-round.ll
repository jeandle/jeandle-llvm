; REQUIRES: asserts
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=off -debug-only=jeandle-inliner,cha-devirtualization,profile-devirtualization -jeandle-vm-callback-log=%S/Inputs/mixed-cha-profile-round.cblog %s 2>&1 | FileCheck %s
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=converged -jeandle-inline-pea-trace -debug-only=jeandle-inliner,cha-devirtualization,profile-devirtualization -jeandle-vm-callback-log=%S/Inputs/mixed-cha-profile-round.cblog %s 2>&1 | FileCheck %s --implicit-check-not='INLINE-PEA begin'
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=converged -jeandle-inline-pea-budget=0 -debug-only=jeandle-inliner,cha-devirtualization,profile-devirtualization -jeandle-vm-callback-log=%S/Inputs/mixed-cha-profile-round.cblog %s 2>&1 | FileCheck %s

; Inlining helper exposes an earlier interface call on an unknown receiver
; and a later call on an exact receiver. CHA resolves only the latter. Profile
; refinement must resolve the former before the next inline round, preserving
; their IR order for VM inline policy. The callback replay verifies scheduling;
; TestInlineMixedBudget exercises the corresponding real VM bytecode budget.

@jeandle.personality = global ptr null

declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare hotspotcc ptr @jeandle.load_klass(ptr addrspace(1)) #7
declare hotspotcc i1 @jeandle.check_exact_klass(ptr, ptr) #7
declare hotspotcc i32 @Op_apply(ptr addrspace(1)) #3 gc "hotspotgc"

define hotspotcc i32 @root(ptr addrspace(1) nonnull %b, ptr addrspace(1) nonnull "java-klass"="500" "java-klass-exact" %a) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %result = invoke hotspotcc i32 @helper(ptr addrspace(1) %b, ptr addrspace(1) %a) #4 [ "deopt"(i64 0, i32 3, i32 3) ]
          to label %normal unwind label %unwind
normal:
  ret i32 %result
unwind:
  %exception = landingpad i64 cleanup
  ret i32 -1
}

define available_externally hotspotcc i32 @helper(ptr addrspace(1) %b, ptr addrspace(1) %a) #1 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %b.result = invoke hotspotcc i32 @Op_apply(ptr addrspace(1) %b) #5 [ "deopt"(i64 393233, i64 101, i64 0, i32 2, i32 2) ]
          to label %second unwind label %unwind
second:
  %a.result = invoke hotspotcc i32 @Op_apply(ptr addrspace(1) %a) #6 [ "deopt"(i64 393233, i64 101, i64 0, i32 9, i32 9) ]
          to label %normal unwind label %unwind
normal:
  %sum = add i32 %b.result, %a.result
  ret i32 %sum
unwind:
  %exception = landingpad i64 cleanup
  resume i64 %exception
}

define available_externally hotspotcc i32 @B_apply(ptr addrspace(1) %receiver) #2 gc "hotspotgc" {
entry:
  ret i32 7
}

define available_externally hotspotcc i32 @A_apply(ptr addrspace(1) %receiver) #8 gc "hotspotgc" {
entry:
  ret i32 11
}

attributes #0 = { "java-method"="100" }
attributes #1 = { "java-method"="101" }
attributes #2 = { "java-method"="202" }
attributes #3 = { "java-method"="200" }
attributes #4 = { "monomorphic-target" }
attributes #5 = { "bytecode"="invokeinterface" "declared-holder"="300" "statepoint-id"="42" "statepoint-num-patch-bytes"="15" }
attributes #6 = { "bytecode"="invokeinterface" "declared-holder"="300" "statepoint-id"="43" "statepoint-num-patch-bytes"="15" }
attributes #7 = { noinline "lower-phase"="1" }
attributes #8 = { "java-method"="201" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!dynamic-call-patch-size = !{!1}
!0 = !{i32 5}
!1 = !{i32 15}

; CHECK: JeandleInliner begin
; CHECK: inlined{{ +}}for root @3 -> helper
; CHECK: JeandleInliner end
; CHECK: CHA: devirtualized {{.*}}@A_apply(
; CHECK-NOT: JeandleInliner begin
; CHECK: Profile devirtualized {{.*}}@B_apply(
; CHECK: JeandleInliner begin
; CHECK: inlined{{ +}}for helper @2 -> B_apply
; CHECK: inlined{{ +}}for helper @9 -> A_apply
; CHECK: JeandleInliner end
; CHECK-LABEL: define hotspotcc i32 @root(
; CHECK-NOT: @helper
; CHECK-NOT: @Op_apply
; CHECK-NOT: @B_apply
; CHECK-NOT: @A_apply
; CHECK: ret i32 18
; CHECK-NOT: define available_externally
