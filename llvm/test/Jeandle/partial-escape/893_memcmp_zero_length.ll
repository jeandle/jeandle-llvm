; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/893_memcmp_zero_length.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; Two virtual byte[0] compared over zero bytes: the length covers both empty
; payloads exactly, the cell scan is empty, and bcmp of nothing is equal. The
; comparison folds to 0 and both allocations disappear.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)

declare i32 @__gxx_personality_v0(...)

define i1 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 0, i32 16, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 0, i32 16, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %lb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %rb = getelementptr i8, ptr addrspace(1) %b, i32 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %lb, ptr addrspace(1) %rb, i64 0)
  %ne = icmp ne i32 %r, 0
  ret i1 %ne
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE: PEA: ReplaceCall function=@test {{.*}}jeandle.memcmp
; TRACE: PEA stats @test: NeverEscapes=2 PartiallyEscapes=0 AlwaysEscapes=0
; TRACE: PEA memcmp folds @test: 1
; CHECK-LABEL: define i1 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.memcmp
; CHECK-NOT: poison
; CHECK: ret i1 false

!java-method-compilation = !{}
