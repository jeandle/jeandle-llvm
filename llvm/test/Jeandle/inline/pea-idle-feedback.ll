; RUN: opt -S -verify-each -passes=jeandle-inline-driver -jeandle-inline-pea-trace -jeandle-dump-pea-ir-function=root -jeandle-vm-callback-log=%S/Inputs/pea-nested-feedback.cblog %s 2>&1 | FileCheck %s --implicit-check-not='run=2'

; The allocation escapes independently of the unknown receiver. Once PEA
; reaches a fixpoint, unused feedback budget must not cause another run.

@jeandle.personality = global ptr null

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc void @opaque_sink(ptr addrspace(1))
declare hotspotcc i32 @virtual_target(ptr addrspace(1)) #1 gc "hotspotgc"

define hotspotcc i32 @root(ptr addrspace(1) %receiver) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %object = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false)
          to label %body unwind label %unwind
body:
  call hotspotcc void @opaque_sink(ptr addrspace(1) %object)
  %result = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %receiver) #2 [ "deopt"(i64 0, i32 7, i32 7) ]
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

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!0 = !{i32 5}

; CHECK: INLINE-PEA begin function=root iteration=0 run=1
; CHECK: PEA-SUMMARY function root rounds={{[12]}} stop=fixpoint
; CHECK: ; ModuleID =
; CHECK: define hotspotcc i32 @root(
; CHECK: %object = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: call hotspotcc void @opaque_sink(ptr addrspace(1) %object)
; CHECK: %result = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %receiver)
