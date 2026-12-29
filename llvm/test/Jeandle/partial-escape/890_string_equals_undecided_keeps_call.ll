; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/890_string_equals_undecided_keeps_call.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; jeandle.string_equals over two virtual byte[4] whose first cell pair holds
; two runtime bytes and whose remaining pairs are equal. No pair is provably
; distinct, so the undecided first pair rules out the "equal" verdict without
; settling "not equal": the call must stay and both value arrays materialize
; at it. (878 is the counterpart where a later distinct pair decides the
; comparison.)

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.string_equals(ptr addrspace(1), ptr addrspace(1), i32)

declare i32 @__gxx_personality_v0(...)

define i32 @test(i8 %x, i8 %y) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 %x, ptr addrspace(1) %a0 unordered, align 1
  %a1 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 17
  store atomic i8 1, ptr addrspace(1) %a1 unordered, align 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  store atomic i8 %y, ptr addrspace(1) %b0 unordered, align 1
  %b1 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 17
  store atomic i8 1, ptr addrspace(1) %b1 unordered, align 1
  %r = call i32 @jeandle.string_equals(ptr addrspace(1) %a, ptr addrspace(1) %b, i32 4)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE-NOT: PEA: ReplaceCall function=@test {{.*}}jeandle.string_equals
; TRACE: PEA stats @test: NeverEscapes=0 PartiallyEscapes=2 AlwaysEscapes=0
; CHECK-LABEL: define i32 @test
; CHECK: jeandle.new_array
; CHECK: call i32 @jeandle.string_equals
; CHECK-NOT: poison
; CHECK: ret i32 %r

!java-method-compilation = !{}
