; RUN: opt -S -verify-each -stats -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/pea-devirt.cblog %s 2>&1 | FileCheck %s --check-prefix=CHECK --check-prefix=STATS

; Same root as pea-devirt.ll, but the Holder escapes to a global right after
; its allocation, before the field store and the call. PEA can therefore never
; virtualize it: the Add, stored into the Holder's field, escapes with it and
; again as the receiver of the still-virtual Op.apply. The driver runs one
; PEA refinement round, the transform has nothing to apply, so the round is
; not productive, no call site is devirtualized, and the driver stops after
; the idle probe.

@jeandle.personality = global ptr null
@escape = external global ptr addrspace(1)

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare i32 @llvm.experimental.deoptimize.i32(...)
declare hotspotcc void @Helper_log() #4 gc "hotspotgc"
declare hotspotcc i32 @Holder_run(ptr addrspace(1)) #1 gc "hotspotgc"

define hotspotcc i32 @root() #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %OrigPcSlot = alloca i64, align 8
  %h = invoke hotspotcc noundef nonnull "java-klass"="500" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 500 to ptr), i32 24, i1 false) [ "deopt"(i64 0, i32 0, i32 0, i64 327695, ptr %OrigPcSlot) ]
      to label %alloc_add unwind label %unwind

alloc_add:
  ; The Holder escapes: it is published to a global.
  store ptr addrspace(1) %h, ptr @escape, align 8
  %op = invoke hotspotcc noundef nonnull "java-klass"="600" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 600 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 4, i32 4, i64 12, ptr addrspace(1) %h, i64 327695, ptr %OrigPcSlot) ]
      to label %init unwind label %unwind

init:
  %slot = getelementptr inbounds nuw i8, ptr addrspace(1) %h, i64 12
  store atomic ptr addrspace(1) %op, ptr addrspace(1) %slot unordered, align 8
  invoke hotspotcc void @Helper_log() #3 [ "deopt"(i64 0, i32 9, i32 9, i64 12, ptr addrspace(1) %h, i64 327695, ptr %OrigPcSlot) ]
      to label %call_run unwind label %unwind

call_run:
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
attributes #3 = { "monomorphic-target" "bytecode"="invokestatic" "declared-holder"="700" "statepoint-id"="3" "statepoint-num-patch-bytes"="5" }
attributes #4 = { "java-method"="104" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!dynamic-call-patch-size = !{!1}

!0 = !{i32 5}
!1 = !{i32 15}

; CHECK-LABEL: define hotspotcc i32 @root(
; CHECK: invoke {{.*}}@jeandle.new_instance
; CHECK: invoke {{.*}}@Op_apply
; CHECK-NOT: define available_externally

; STATS: Statistics Collected
; STATS-NOT: jeandle-inline-driver - Number of call sites devirtualized
; STATS-NOT: jeandle-inline-driver - Number of productive PEA refinement rounds
; STATS: 1 jeandle-inline-driver - Number of PEA refinement rounds
