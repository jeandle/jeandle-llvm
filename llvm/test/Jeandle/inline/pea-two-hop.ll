; RUN: opt -S -verify-each -stats -jeandle-inline-pea-rounds=1 -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/pea-two-hop.cblog %s 2>&1 | FileCheck %s --check-prefix=CHECK --check-prefix=ONE-ROUND
; RUN: opt -S -verify-each -stats -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/pea-two-hop.cblog %s 2>&1 | FileCheck %s --check-prefix=CHECK --check-prefix=TWO-ROUNDS

; Two chained interface calls, each behind a field load that only PEA can
; forward (Helper.log(), which the VM declines to inline, sits between the
; stores and the loads):
;
;   root:      holder.inner = new Inner(); inner.add = new Add(); holder.run()
;   Holder.run:  this.inner.apply()      -> Op.apply,   implemented by Inner
;   Inner.apply: this.add.apply()        -> Op2.apply,  implemented by Add
;
; Each PEA refinement round can only expose the next hop: round 1 virtualizes
; the Holder (so Op.apply is devirtualized to Inner.apply and inlined), round 2
; virtualizes the Inner (so Op2.apply is devirtualized to Add.apply and
; inlined). With a budget of one round the second hop stays virtual.

@jeandle.personality = global ptr null

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare i32 @llvm.experimental.deoptimize.i32(...)
declare hotspotcc void @Helper_log() #4 gc "hotspotgc"
declare hotspotcc i32 @Holder_run(ptr addrspace(1)) #1 gc "hotspotgc"

define hotspotcc i32 @root() #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %OrigPcSlot = alloca i64, align 8
  ; new Inner()
  %inner = invoke hotspotcc noundef nonnull "java-klass"="700" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 700 to ptr), i32 24, i1 false) [ "deopt"(i64 0, i32 0, i32 0, i64 327695, ptr %OrigPcSlot) ]
      to label %alloc_add unwind label %unwind

alloc_add:
  ; new Add()
  %add = invoke hotspotcc noundef nonnull "java-klass"="600" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 600 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 4, i32 4, i64 12, ptr addrspace(1) %inner, i64 327695, ptr %OrigPcSlot) ]
      to label %alloc_holder unwind label %unwind

alloc_holder:
  ; new Holder()
  %h = invoke hotspotcc noundef nonnull "java-klass"="500" "java-klass-exact" ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 500 to ptr), i32 24, i1 false) [ "deopt"(i64 0, i32 8, i32 8, i64 12, ptr addrspace(1) %inner, i64 4294967308, ptr addrspace(1) %add, i64 327695, ptr %OrigPcSlot) ]
      to label %init unwind label %unwind

init:
  ; holder.inner = inner; inner.add = add
  %h.inner = getelementptr inbounds nuw i8, ptr addrspace(1) %h, i64 12
  store atomic ptr addrspace(1) %inner, ptr addrspace(1) %h.inner unordered, align 8
  %inner.add = getelementptr inbounds nuw i8, ptr addrspace(1) %inner, i64 12
  store atomic ptr addrspace(1) %add, ptr addrspace(1) %inner.add unordered, align 8
  ; Helper.log(); locals 0..2 hold inner, add, holder
  invoke hotspotcc void @Helper_log() #3 [ "deopt"(i64 0, i32 20, i32 20, i64 12, ptr addrspace(1) %inner, i64 4294967308, ptr addrspace(1) %add, i64 8589934604, ptr addrspace(1) %h, i64 327695, ptr %OrigPcSlot) ]
      to label %call_run unwind label %unwind

call_run:
  ; holder.run() with holder on the expression stack
  %r = invoke hotspotcc i32 @Holder_run(ptr addrspace(1) %h) #2 [ "deopt"(i64 0, i32 25, i32 25, i64 12, ptr addrspace(1) %inner, i64 4294967308, ptr addrspace(1) %add, i64 8589934604, ptr addrspace(1) %h, i64 65548, ptr addrspace(1) %h, i64 327695, ptr %OrigPcSlot) ]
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
attributes #3 = { "monomorphic-target" "bytecode"="invokestatic" "declared-holder"="701" "statepoint-id"="3" "statepoint-num-patch-bytes"="5" }
attributes #4 = { "java-method"="104" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!dynamic-call-patch-size = !{!1}

!0 = !{i32 5}
!1 = !{i32 15}

; Both runs devirtualize and inline the first hop in refinement round 1.
; CHECK-LABEL: define hotspotcc i32 @root(
; CHECK-NOT: call {{.*}}@Op_apply
; CHECK-NOT: invoke {{.*}}@Op_apply
; CHECK-NOT: define available_externally

; One budgeted round: the Inner allocation keeps escaping as the receiver of
; the still-virtual Op2.apply.
; ONE-ROUND: invoke {{.*}}@Op2_apply
; ONE-ROUND: 1 jeandle-inline-driver - Number of call sites devirtualized after a PEA refinement round
; ONE-ROUND: 1 jeandle-inline-driver - Number of productive PEA refinement rounds
; ONE-ROUND: 1 jeandle-inline-driver - Number of PEA refinement rounds

; Two rounds expose and inline the second hop as well.
; TWO-ROUNDS-NOT: call {{.*}}@Op2_apply
; TWO-ROUNDS-NOT: invoke {{.*}}@Op2_apply
; TWO-ROUNDS: 2 jeandle-inline-driver - Number of call sites devirtualized after a PEA refinement round
; TWO-ROUNDS: 2 jeandle-inline-driver - Number of productive PEA refinement rounds
; TWO-ROUNDS: 2 jeandle-inline-driver - Number of PEA refinement rounds
