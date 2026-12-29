; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/891_string_compare_undecided_keeps_call.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; jeandle.string_compare returns at the first differing pair, so an
; undecided pair hides the sign of every later pair and the call must stay
; even when a later pair is provably distinct. The positive control has the
; same shape with every pair decided: the comparison folds to the first
; difference and both arrays disappear, which proves the undecided case
; reaches the handler and is refused for its undecided pair alone.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.string_compare(ptr addrspace(1), i32, ptr addrspace(1), i32, i32)

declare i32 @__gxx_personality_v0(...)

define i32 @compareUndecided(i8 %x, i8 %y) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 2, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 %x, ptr addrspace(1) %a0 unordered, align 1
  %a1 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 17
  store atomic i8 5, ptr addrspace(1) %a1 unordered, align 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 2, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  store atomic i8 %y, ptr addrspace(1) %b0 unordered, align 1
  %b1 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 17
  store atomic i8 9, ptr addrspace(1) %b1 unordered, align 1
  %r = call i32 @jeandle.string_compare(ptr addrspace(1) %a, i32 2, ptr addrspace(1) %b, i32 2, i32 0)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

define i32 @compareDistinct() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 2, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 1, ptr addrspace(1) %a0 unordered, align 1
  %a1 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 17
  store atomic i8 5, ptr addrspace(1) %a1 unordered, align 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 2, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  store atomic i8 1, ptr addrspace(1) %b0 unordered, align 1
  %b1 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 17
  store atomic i8 9, ptr addrspace(1) %b1 unordered, align 1
  %r = call i32 @jeandle.string_compare(ptr addrspace(1) %a, i32 2, ptr addrspace(1) %b, i32 2, i32 0)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE-NOT: PEA: ReplaceCall function=@compareUndecided {{.*}}jeandle.string_compare
; TRACE: PEA stats @compareUndecided: NeverEscapes=0 PartiallyEscapes=2 AlwaysEscapes=0
; TRACE: PEA: ReplaceCall function=@compareDistinct {{.*}}jeandle.string_compare
; TRACE: PEA stats @compareDistinct: NeverEscapes=2 PartiallyEscapes=0 AlwaysEscapes=0
; CHECK-LABEL: define i32 @compareUndecided
; CHECK: jeandle.new_array
; CHECK: call i32 @jeandle.string_compare
; CHECK-NOT: poison
; CHECK: ret i32 %r

; CHECK-LABEL: define i32 @compareDistinct
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.string_compare
; CHECK-NOT: poison
; CHECK: ret i32 -4

!java-method-compilation = !{}
