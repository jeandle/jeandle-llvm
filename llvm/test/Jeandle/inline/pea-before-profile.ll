; RUN: opt -S -passes=jeandle-inline-driver -jeandle-inline-pea=converged -jeandle-dump-pea-ir-function=root -jeandle-vm-callback-log=%S/Inputs/pea-before-profile.cblog %s 2>&1 | FileCheck %s

; PEA must see the unresolved virtual invoke before profile specialization.
; Field forwarding reveals the exact receiver, so CHA can select its target
; without first creating a profiled path and a deoptimization guard.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare hotspotcc ptr @jeandle.load_klass(ptr addrspace(1)) #3
declare hotspotcc i1 @jeandle.check_exact_klass(ptr, ptr) #3
declare hotspotcc i32 @virtual_target(ptr addrspace(1)) #1 gc "hotspotgc"
@jeandle.personality = global ptr null

define hotspotcc i32 @root(ptr addrspace(1) nonnull "java-klass"="500" "java-klass-exact" %receiver) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %holder = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false)
            to label %body unwind label %unwind
body:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 8
  store atomic ptr addrspace(1) %receiver, ptr addrspace(1) %field unordered, align 8
  %loaded = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8
  %result = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %loaded) #2 [ "deopt"(i64 0, i32 7, i32 7) ]
            to label %normal unwind label %unwind
normal:
  ret i32 %result
unwind:
  %exception = landingpad i64 cleanup
  ret i32 -1
}
attributes #0 = { "java-method"="100" }
attributes #1 = { "java-method"="200" }
attributes #2 = { "bytecode"="invokevirtual" "declared-holder"="300" "statepoint-id"="42" "statepoint-num-patch-bytes"="15" }
attributes #3 = { noinline "lower-phase"="1" }
!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!0 = !{i32 5}

; CHECK: PEA-DUMP before iter=0 function root
; CHECK: %loaded = load atomic ptr addrspace(1)
; CHECK: invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %loaded)
; CHECK: PEA-DUMP after iter=0 function root
; CHECK: invoke hotspotcc i32 @virtual_target(ptr addrspace(1){{( nonnull)?}} %receiver)
; CHECK: PEA-SUMMARY function root
; CHECK: ; ModuleID =
; CHECK: define hotspotcc i32 @root(
; CHECK-NEXT: entry:
; CHECK-NEXT: ret i32 42
