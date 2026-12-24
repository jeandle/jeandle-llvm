; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/885_assume_operand_bundle.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; A jeandle.assume_java_type carrying an operand bundle is not the identity
; wrapper shape PEA recognizes (the frontend emits it without bundles). The
; call takes the generic escape path: the virtual argument materializes at
; the call, the call survives on the real allocation and the load through
; its result reads the real object.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1))

declare i32 @__gxx_personality_v0(...)

define i32 @test(i32 %value) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %OrigPcSlot = alloca i64, align 8
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
         ptr inttoptr (i64 5555 to ptr), i32 16, i1 false)
      to label %n unwind label %u
n:
  %slot = getelementptr inbounds i8, ptr addrspace(1) %o, i64 8
  store atomic i32 7, ptr addrspace(1) %slot unordered, align 4
  %a = call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o) #0 [ "deopt"(i64 0, i32 9, i32 9, i64 10, i32 %value, i64 4294967395, i32 0, i64 8589934691, i32 0, i64 327695, ptr %OrigPcSlot) ]
  %p = getelementptr inbounds i8, ptr addrspace(1) %a, i64 8
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  ret i32 %v
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

attributes #0 = { "java-klass"="5555" }

; The wrapper is never replaced; the object is materialized at the call.
; TRACE-NOT: PEA: ReplaceCall function=@test {{.*}}jeandle.assume_java_type
; TRACE: PEA stats @test: NeverEscapes=0 PartiallyEscapes=1 AlwaysEscapes=0
; CHECK-LABEL: define i32 @test(
; CHECK: invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o) #{{[0-9]+}} [ "deopt"(
; CHECK: load atomic i32, ptr addrspace(1) %p unordered, align 4
; CHECK-NOT: poison
; CHECK: ret i32 %v

!java-method-compilation = !{}
