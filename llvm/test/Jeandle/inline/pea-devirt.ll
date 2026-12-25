; RUN: opt -S -verify-each -stats -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/pea-devirt.cblog %s 2>&1 | FileCheck %s --check-prefix=IR --check-prefix=STATS
; RUN: opt -S -verify-each -stats -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/pea-devirt-policy-denied.cblog %s 2>&1 | FileCheck %s --check-prefix=POLICY --check-prefix=POLICY-STATS

; The root allocates a Holder (klass 500) whose field at offset 12 holds a
; freshly allocated Add (klass 600), calls Helper.log() (which the VM declines
; to inline) and then Holder.run(). Holder.run loads the field and invokes
; Op.apply() on it. That call site carries no monomorphic-target attribute,
; so the inline round skips it, and devirtualization cannot resolve it
; either: the receiver is a field load only typed as the interface Op (klass
; 550). The Helper.log() invoke between the store and the load keeps the
; per-round cleanup (EarlyCSE) from forwarding the stored allocation.
;
; The driver's PEA refinement step virtualizes the Holder and replaces the
; field load with the stored Add allocation. With the exact receiver type CHA
; devirtualization tags Op.apply as Add.apply, which the next inline round
; inlines (the inline-scope-id of the call site must survive the PEA deopt
; pool rewrite). Add.apply's deopt call is merged onto the PEA-rewritten
; two-frame bundle, and a second PEA refinement round virtualizes the Add
; allocation, whose only remaining uses are deopt operands.

@jeandle.personality = global ptr null

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare i32 @llvm.experimental.deoptimize.i32(...)
declare hotspotcc void @Helper_log() #4 gc "hotspotgc"
declare hotspotcc i32 @Holder_run(ptr addrspace(1)) #1 gc "hotspotgc"

define hotspotcc i32 @root() #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %OrigPcSlot = alloca i64, align 8
  ; new Holder()
  %h = invoke hotspotcc noundef nonnull "java-klass"="500" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 500 to ptr), i32 24, i1 false) [ "deopt"(i64 0, i32 0, i32 0, i64 327695, ptr %OrigPcSlot) ]
      to label %alloc_add unwind label %unwind

alloc_add:
  ; new Add()
  %op = invoke hotspotcc noundef nonnull "java-klass"="600" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 600 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 4, i32 4, i64 12, ptr addrspace(1) %h, i64 327695, ptr %OrigPcSlot) ]
      to label %init unwind label %unwind

init:
  ; holder.op = op
  %slot = getelementptr inbounds nuw i8, ptr addrspace(1) %h, i64 12
  store atomic ptr addrspace(1) %op, ptr addrspace(1) %slot unordered, align 8
  ; Helper.log(); holder stays in local 0
  invoke hotspotcc void @Helper_log() #3 [ "deopt"(i64 0, i32 9, i32 9, i64 12, ptr addrspace(1) %h, i64 327695, ptr %OrigPcSlot) ]
      to label %call_run unwind label %unwind

call_run:
  ; holder.run() with holder in local 0 and on the expression stack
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

; Both allocations are virtualized: the Holder in the first refinement round,
; the Add in the second once its only non-deopt use (the receiver of the
; devirtualized call) has been inlined away.
; IR-LABEL: define hotspotcc i32 @root(
; IR-NOT: jeandle.new_instance
; IR-NOT: call {{.*}}@Op_apply
; IR-NOT: invoke {{.*}}@Op_apply
; IR-NOT: call {{.*}}@Add_apply
; IR-NOT: invoke {{.*}}@Add_apply
; IR: call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) [ "deopt"(
; IR-NEXT: ret i32
; IR-NOT: define available_externally

; STATS: 1 jeandle-inline-driver - Number of call sites devirtualized after a PEA refinement round
; STATS: 2 jeandle-inline-driver - Number of productive PEA refinement rounds
; STATS: 2 jeandle-inline-driver - Number of PEA refinement rounds

; An inline policy that declines Holder.run (as an accessor-only policy
; would) leaves the interface call inside the callee, out of the root. The
; refinement step still runs once: PEA folds the field store and rewrites the
; deopt bundles while the Holder is virtual, then has to materialize both
; allocations again at the call that publishes it. Nothing is devirtualized,
; so the IR is no longer dirty for PEA and the driver stops after the next
; idle iteration without a second round.
; POLICY-LABEL: define hotspotcc i32 @root(
; POLICY-COUNT-2: invoke {{.*}}@jeandle.new_instance
; POLICY: invoke {{.*}}@Holder_run
; POLICY-STATS: Statistics Collected
; POLICY-STATS-NOT: jeandle-inline-driver - Number of call sites devirtualized
; POLICY-STATS: 1 jeandle-inline-driver - Number of productive PEA refinement rounds
; POLICY-STATS: 1 jeandle-inline-driver - Number of PEA refinement rounds
