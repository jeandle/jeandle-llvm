; RUN: opt -S -verify-each -passes="function(profile-devirtualization)" -jeandle-vm-callback-log=%S/Inputs/pooled-null-pre-call.cblog %s 2>&1 | FileCheck %s
; RUN: opt -S -verify-each -passes="function(profile-devirtualization),expand-narrow-oop-cast,java-operation-lower<phase=0>,java-operation-lower<phase=1>" -jeandle-vm-callback-log=%S/Inputs/pooled-null-pre-call.cblog %s 2>&1 | FileCheck %s --check-prefix=LOWER

; PEA may forward a default compressed reference into an outer frame while
; an inlinee retains a virtual object. Profile guards must preserve that state
; and restore receiver/arguments after the current expression stack.

@jeandle.personality = global ptr null

define hotspotcc ptr addrspace(0) @jeandle.load_klass(ptr addrspace(1) %oop) #3 {
entry:
  %actual = load atomic ptr addrspace(0), ptr addrspace(1) %oop unordered, align 8
  ret ptr addrspace(0) %actual
}

define hotspotcc i1 @jeandle.check_exact_klass(ptr addrspace(0) %expected, ptr addrspace(0) %actual) #4 {
entry:
  %matches = icmp eq ptr addrspace(0) %actual, %expected
  ret i1 %matches
}

declare hotspotcc i32 @Virtual_target(ptr addrspace(1)) #1 gc "hotspotgc"

define hotspotcc i32 @caller(ptr addrspace(1) %recv, i64 %wide, double %dbl, ptr %lock, ptr %pc) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %ret = invoke hotspotcc i32 @Virtual_target(ptr addrspace(1) %recv) #2 [ "deopt"(i64 0, i32 5, i32 5,
      i64 262156, i64 4096, i32 1,
        i64 51539607564, ptr addrspace(1) addrspacecast (ptr addrspace(3) null to ptr addrspace(1)),
      i64 12, ptr addrspace(1) addrspacecast (ptr addrspace(3) null to ptr addrspace(1)),
      i64 327695, ptr %pc,
      i64 393233, i64 100, i64 0, i32 7, i32 7,
      i64 524300, i32 0,
      i64 589836, i32 0,
      i64 4295032843, i64 %wide,
      i64 12884967431, double %dbl,
      i64 196620, ptr addrspace(1) %recv, ptr %lock) ]
          to label %normal unwind label %unwind

normal:
  ret i32 %ret

unwind:
  %lp = landingpad i64
          cleanup
  ret i32 -1
}

attributes #0 = { "java-method"="100" "use-compressed-oops" }
attributes #1 = { "java-method"="200" }
attributes #2 = { "bytecode"="invokevirtual" "call-site"="900" "call-stub"="virtual_call" "declared-holder"="300" "statepoint-id"="42" "statepoint-num-patch-bytes"="15" }
attributes #3 = { noinline "lower-phase"="1" }
attributes #4 = { noinline "lower-phase"="1" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}

!0 = !{i32 5}

; CHECK-LABEL: bci_profile_devirt_7_exact_receiver_fail:
; CHECK: call hotspotcc i32 {{.*}}@llvm.experimental.deoptimize.i32(i32 {{-?[0-9]+}}) [ "deopt"(i64 0, i32 5, i32 5, i64 262156, i64 4096, i32 1, i64 51539607564, ptr addrspace(1) addrspacecast (ptr addrspace(3) null to ptr addrspace(1)), i64 12, ptr addrspace(1) addrspacecast (ptr addrspace(3) null to ptr addrspace(1)), i64 327695, ptr %pc, i64 393233, i64 100, i64 0, i32 7, i32 7, i64 524300, i32 0, i64 589836, i32 0, i64 4295032843, i64 %wide, i64 12884967431, double %dbl, i64 21474902028, ptr addrspace(1) %recv, i64 196620, ptr addrspace(1) %recv, ptr %lock) ]
; CHECK-LABEL: bci_profile_devirt_7_exact_receiver_0_pass:
; CHECK: invoke hotspotcc i32 @Profiled_target_0(
; LOWER-LABEL: bci_profile_devirt_7_exact_receiver_fail:
; LOWER: call hotspotcc i32 {{.*}}@llvm.experimental.deoptimize.i32(i32 {{-?[0-9]+}}) [ "deopt"(i64 0, i32 5, i32 5, i64 262156, i64 4096, i32 1, i64 51539607564, ptr addrspace(1) null, i64 12, ptr addrspace(1) null, i64 327695, ptr %pc, i64 393233, i64 100, i64 0, i32 7, i32 7, i64 524300, i32 0, i64 589836, i32 0, i64 4295032843, i64 %wide, i64 12884967431, double %dbl, i64 21474902028, ptr addrspace(1) %recv, i64 196620, ptr addrspace(1) %recv, ptr %lock) ]
