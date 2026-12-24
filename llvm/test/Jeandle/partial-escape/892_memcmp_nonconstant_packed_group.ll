; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/892_memcmp_nonconstant_packed_group.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@VMOptions.UseCompressedOops = constant i1 true

; Two virtual byte[8] are each initialized by one i64 store, but the right
; group holds a runtime value. A cell can only be extracted from a wider
; constant group; reading one out of a non-constant group would need placed
; instructions, so the right cells are unreadable: no pair is decided and the
; comparison stays with both arrays materialized under it.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)

declare i32 @__gxx_personality_v0(...)

define i1 @test(i64 %v) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 8, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 8, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %pa = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i64 72623859790382856, ptr addrspace(1) %pa, align 8
  %pb = getelementptr i8, ptr addrspace(1) %b, i64 16
  store i64 %v, ptr addrspace(1) %pb, align 8
  %lb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %rb = getelementptr i8, ptr addrspace(1) %b, i32 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %lb, ptr addrspace(1) %rb, i64 8)
  %ne = icmp ne i32 %r, 0
  ret i1 %ne
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE-NOT: PEA: ReplaceCall function=@test {{.*}}jeandle.memcmp
; TRACE: PEA stats @test: NeverEscapes=0 PartiallyEscapes=2 AlwaysEscapes=0
; TRACE: PEA memcmp folds @test: 0
; CHECK-LABEL: define i1 @test
; CHECK: jeandle.new_array
; CHECK: call hotspotcc i32 @jeandle.memcmp
; CHECK-NOT: poison
; CHECK: ret i1 %ne

!java-method-compilation = !{}
