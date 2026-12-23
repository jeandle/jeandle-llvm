; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/884_assume_owner_ineligible.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; The wrapped object passes a jeandle.check_if_value_based whose exact klass
; is value-based. PEA records the wrapper's identity ReplaceCall while the
; object is eligible, then the check drops the object's eligibility; the
; effect owned by it is discarded with the elimination, so the wrapper call
; stays in IR on the real allocation and the load through it stays real.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1))
declare hotspotcc i1 @jeandle.check_if_value_based(ptr addrspace(1))
declare void @sink(i1)

declare i32 @__gxx_personality_v0(...)

define i32 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
         ptr inttoptr (i64 7777 to ptr), i32 16, i1 false)
      to label %n unwind label %u
n:
  %slot = getelementptr inbounds i8, ptr addrspace(1) %o, i64 8
  store atomic i32 7, ptr addrspace(1) %slot unordered, align 4
  %a = call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o) #0
  %p = getelementptr inbounds i8, ptr addrspace(1) %a, i64 8
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %vb = call hotspotcc i1 @jeandle.check_if_value_based(ptr addrspace(1) %o)
  call void @sink(i1 %vb)
  %sum = add i32 %v, 1
  ret i32 %sum
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

attributes #0 = { "java-klass"="7777" }

; The trace lists only committed effects: the wrapper's ReplaceCall is absent.
; TRACE-NOT: PEA: ReplaceCall function=@test {{.*}}jeandle.assume_java_type
; TRACE: PEA stats @test: NeverEscapes=0 PartiallyEscapes=0 AlwaysEscapes=1
; CHECK-LABEL: define i32 @test
; CHECK: invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o) #{{[0-9]+}}
; CHECK: load atomic i32, ptr addrspace(1) %p unordered, align 4
; CHECK: call hotspotcc i1 @jeandle.check_if_value_based(ptr addrspace(1) %o)
; CHECK-NOT: poison
; CHECK: ret i32 %sum

!java-method-compilation = !{}
