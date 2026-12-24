; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/871_memcmp_self.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; Both memcmp operands are derived from the same virtual array: the comparison
; covers one object against itself and folds to equal without materializing.
; Each cell pairs with itself, so a constant cell proves the pair equal by
; value and a runtime cell proves it equal as the same SSA value.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)
declare i32 @__gxx_personality_v0(...)

define i1 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %n unwind label %u
n:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 7, ptr addrspace(1) %a0 unordered, align 1
  %lb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %rb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %lb, ptr addrspace(1) %rb, i64 4)
  %ne = icmp ne i32 %r, 0
  ret i1 %ne
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

define i1 @selfRuntime(i8 %v) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %n unwind label %u
n:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 %v, ptr addrspace(1) %a0 unordered, align 1
  %lb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %rb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %lb, ptr addrspace(1) %rb, i64 4)
  %ne = icmp ne i32 %r, 0
  ret i1 %ne
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE: PEA: ReplaceCall function=@test {{.*}}jeandle.memcmp
; TRACE: PEA stats @test: NeverEscapes=1 PartiallyEscapes=0 AlwaysEscapes=0
; TRACE: PEA memcmp folds @test: 1
; TRACE: PEA: ReplaceCall function=@selfRuntime {{.*}}jeandle.memcmp
; TRACE: PEA stats @selfRuntime: NeverEscapes=1 PartiallyEscapes=0 AlwaysEscapes=0
; TRACE: PEA memcmp folds @selfRuntime: 1
; CHECK-LABEL: define i1 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.memcmp
; CHECK-NOT: poison
; CHECK: ret i1 false

; CHECK-LABEL: define i1 @selfRuntime
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.memcmp
; CHECK-NOT: store atomic
; CHECK-NOT: poison
; CHECK: ret i1 false

!java-method-compilation = !{}
