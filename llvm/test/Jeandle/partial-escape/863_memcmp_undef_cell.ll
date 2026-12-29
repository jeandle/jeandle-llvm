; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/863_memcmp_undef_cell.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; One cell of the right virtual array is undef: no equality or difference
; can be proven, so both arrays materialize and the real jeandle.memcmp
; survives (never folded from an undef cell). The stats pin that PEA
; analyzed both allocations and classified them as partially escaping.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)

declare i32 @__gxx_personality_v0(...)

define i1 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  %a1 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 17
  store atomic i8 1, ptr addrspace(1) %a0 unordered, align 1
  store atomic i8 2, ptr addrspace(1) %a1 unordered, align 1
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  %b1 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 17
  store atomic i8 1, ptr addrspace(1) %b0 unordered, align 1
  store atomic i8 undef, ptr addrspace(1) %b1 unordered, align 1
  %lb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %rb = getelementptr i8, ptr addrspace(1) %b, i32 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %lb, ptr addrspace(1) %rb, i64 4)
  %ne = icmp ne i32 %r, 0
  ret i1 %ne
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE: PEA stats @test: NeverEscapes=0 PartiallyEscapes=2 AlwaysEscapes=0
; TRACE: PEA memcmp folds @test: 0
; CHECK-LABEL: define i1 @test
; CHECK: jeandle.new_array
; CHECK: call hotspotcc i32 @jeandle.memcmp
; CHECK-NOT: poison
; CHECK: ret i1 %ne

!java-method-compilation = !{}
