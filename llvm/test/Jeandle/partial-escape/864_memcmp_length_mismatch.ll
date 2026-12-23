; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/864_memcmp_length_mismatch.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; The byte length 4 covers the left byte[4] but not the right byte[8]: the
; comparison window cannot be proven inside both arrays, so the fold is
; refused and both allocations stay real under the surviving memcmp. The
; stats pin that PEA analyzed both allocations and classified them as
; partially escaping.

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
         ptr inttoptr (i64 20001 to ptr), i32 8, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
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
