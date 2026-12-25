; RUN: opt -S -verify-each -stats -passes='require<callgraph>,jeandle-inline-driver,print-callgraph' -jeandle-vm-callback-log=%S/Inputs/pea-prepass-changed.cblog %s 2>&1 | FileCheck %s --check-prefix=CHECK --check-prefix=CG --check-prefix=STATS

; No inline round ever changes IR here (the VM declines the only request),
; so the per-round root cleanup never runs and the root reaches the PEA
; refinement step with a dead arraylength call still in it. The Holder
; escapes right after its allocation, so the PEA transform itself is idle,
; but the refinement step's own cleanup (ADCE) removes the dead call. The
; driver must report that change: the call graph cached before the driver is
; invalidated and the one printed after it no longer lists the call.

@jeandle.personality = global ptr null
@escape = external global ptr addrspace(1)

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) noundef) nounwind willreturn memory(read)
declare hotspotcc i32 @Holder_run(ptr addrspace(1)) #1 gc "hotspotgc"

define hotspotcc i32 @root() #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %OrigPcSlot = alloca i64, align 8
  %h = invoke hotspotcc noundef nonnull "java-klass"="500" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 500 to ptr), i32 24, i1 false) [ "deopt"(i64 0, i32 0, i32 0, i64 327695, ptr %OrigPcSlot) ]
      to label %publish unwind label %unwind

publish:
  ; The Holder escapes at once.
  store ptr addrspace(1) %h, ptr @escape, align 8
  ; Dead arraylength: only the refinement step's cleanup removes it.
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %h)
  %r = invoke hotspotcc i32 @Holder_run(ptr addrspace(1) %h) #2 [ "deopt"(i64 0, i32 14, i32 14, i64 12, ptr addrspace(1) %h, i64 65548, ptr addrspace(1) %h, i64 327695, ptr %OrigPcSlot) ]
      to label %normal unwind label %unwind

normal:
  ret i32 %r

unwind:
  %lp = landingpad i32
          cleanup
  ret i32 -1
}

attributes #0 = { "java-method"="1" }
attributes #1 = { "java-method"="101" }
attributes #2 = { "monomorphic-target" "bytecode"="invokevirtual" "declared-holder"="500" "statepoint-id"="1" "statepoint-num-patch-bytes"="5" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!dynamic-call-patch-size = !{!1}

!0 = !{i32 5}
!1 = !{i32 15}

; The call graph printed after the driver was rebuilt after the driver ran,
; not reused from before it: the dead call is gone.
; CG: Call graph node for function: 'root'<<{{.*}}>>
; CG:   CS<{{.*}}> calls function 'jeandle.new_instance'
; CG-NOT: calls function 'jeandle.arraylength'
; CG:   CS<{{.*}}> calls function 'Holder_run'

; CHECK-LABEL: define hotspotcc i32 @root(
; CHECK: invoke {{.*}}@jeandle.new_instance
; CHECK-NOT: call {{.*}}@jeandle.arraylength
; CHECK: invoke {{.*}}@Holder_run

; STATS: Statistics Collected
; STATS-NOT: jeandle-inline-driver - Number of call sites devirtualized
; STATS-NOT: jeandle-inline-driver - Number of productive PEA refinement rounds
; STATS: 1 jeandle-inline-driver - Number of PEA refinement rounds
