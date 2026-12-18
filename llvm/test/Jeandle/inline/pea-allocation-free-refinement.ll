; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=off -jeandle-vm-callback-log=%S/Inputs/pea-allocation-free-refinement.cblog %s 2>&1 | FileCheck %s --check-prefix=OFF
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=converged -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-allocation-free-refinement.cblog %s 2>&1 | FileCheck %s --check-prefix=FEEDBACK --implicit-check-not='INLINE-PEA begin'
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=converged -jeandle-inline-pea-budget=0 -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-allocation-free-refinement.cblog %s 2>&1 | FileCheck %s --check-prefix=FEEDBACK --implicit-check-not='INLINE-PEA begin'
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=converged -jeandle-pea=false -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-allocation-free-refinement.cblog %s 2>&1 | FileCheck %s --check-prefix=FEEDBACK --implicit-check-not='INLINE-PEA begin'
;
; Inlining the identity accessor exposes no calls, but replaces the receiver
; of an existing virtual invoke with an exact-typed argument. Converged
; feedback must devirtualize and inline that invoke without running early PEA,
; including when the PEA budget or master switch disables early analysis.

@jeandle.personality = global ptr null

declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare hotspotcc ptr addrspace(1) @identity(ptr addrspace(1)) #1 gc "hotspotgc"
declare hotspotcc i32 @virtual_target(ptr addrspace(1)) #2 gc "hotspotgc"

define hotspotcc i32 @root(ptr addrspace(1) nonnull "java-klass"="500" "java-klass-exact" %receiver) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %slot = alloca i64
  %opaque = call hotspotcc ptr addrspace(1) @identity(ptr addrspace(1) %receiver) #3 [ "deopt"(i32 0, i32 0, i64 327695, ptr %slot) ]
  %result = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %opaque) #4 [ "deopt"(i32 7, i32 7, i64 327695, ptr %slot) ]
          to label %normal unwind label %unwind

normal:
  ret i32 %result

unwind:
  %exception = landingpad i64 cleanup
  ret i32 -1
}

attributes #0 = { "java-method"="100" }
attributes #1 = { "java-method"="101" }
attributes #2 = { "java-method"="200" }
attributes #3 = { "monomorphic-target" }
attributes #4 = { "bytecode"="invokevirtual" "declared-holder"="300" "statepoint-id"="42" "statepoint-num-patch-bytes"="15" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!dynamic-call-patch-size = !{!1}
!0 = !{i32 5}
!1 = !{i32 15}

; OFF-LABEL: define hotspotcc i32 @root(
; OFF-NOT: @identity
; OFF: %result = invoke hotspotcc i32 @virtual_target(ptr addrspace(1){{.*}} %receiver)
; OFF: ret i32 %
; OFF-NOT: define available_externally

; FEEDBACK: INLINE-PEA round function=root iteration=0 scopes=1 changed=1
; FEEDBACK: INLINE-PEA round function=root iteration=1 scopes=2 changed=1
; FEEDBACK-LABEL: define hotspotcc i32 @root(
; FEEDBACK-NOT: invoke
; FEEDBACK-NOT: @identity
; FEEDBACK-NOT: @virtual_target
; FEEDBACK: ret i32 42
; FEEDBACK-NOT: define available_externally
