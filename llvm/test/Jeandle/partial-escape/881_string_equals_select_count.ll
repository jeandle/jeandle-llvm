; RUN: opt -S -jeandle-pea-iterations=1 -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/881_string_equals_select_count.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; The inlined StringLatin1.equals guards its call with the length check as a
; select: the count operand is `select (arraylength(a) == arraylength(b)),
; arraylength(a), 0`. Both jeandle.arraylength calls fold to the allocation
; length within the same round, so the comparison and the select resolve to a
; constant and jeandle.string_equals folds over the two virtual byte[4]
; payloads without waiting for a later canonicalization round. The single
; round rules out that later round. The length comparison itself depends on
; two different owners, so PEA must not replace it: only the two arraylength
; calls and the comparison call are replaced, and the icmp and select are
; left for the canonicalization after the round.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare i32 @jeandle.string_equals(ptr addrspace(1), ptr addrspace(1), i32)

declare i32 @__gxx_personality_v0(...)

define i32 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 1, ptr addrspace(1) %a0 unordered, align 1
  %a1 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 17
  store atomic i8 2, ptr addrspace(1) %a1 unordered, align 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  store atomic i8 1, ptr addrspace(1) %b0 unordered, align 1
  %b1 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 17
  store atomic i8 2, ptr addrspace(1) %b1 unordered, align 1
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %lb = call i32 @jeandle.arraylength(ptr addrspace(1) %b)
  %same = icmp eq i32 %la, %lb
  %n = select i1 %same, i32 %la, i32 0
  %r = call i32 @jeandle.string_equals(ptr addrspace(1) %a, ptr addrspace(1) %b, i32 %n)
  %ok = and i32 %r, 1
  %res = select i1 %same, i32 %ok, i32 0
  ret i32 %res
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE: PEA: ReplaceCall function=@test [VO=1] {{.*}}jeandle.arraylength
; TRACE-NOT: PEA: ReplaceLoad function=@test {{.*}}icmp eq i32
; TRACE: PEA: ReplaceCall function=@test {{.*}}jeandle.string_equals
; TRACE: PEA stats @test: NeverEscapes=2 PartiallyEscapes=0 AlwaysEscapes=0
; CHECK-LABEL: define i32 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: call i32 @jeandle.string_equals
; CHECK-NOT: poison
; CHECK: ret i32 1

!java-method-compilation = !{}
