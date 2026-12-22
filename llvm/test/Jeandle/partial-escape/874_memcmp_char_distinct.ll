; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/874_memcmp_char_distinct.cblog %s | FileCheck %s

; Two virtual char[4] differ in one constant cell: the comparison folds to
; not-equal and both allocations disappear.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)
declare i32 @__gxx_personality_v0(...)

define i1 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20002 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20002 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  %a1 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 18
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  %b1 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 18
  store atomic i16 258, ptr addrspace(1) %a0 unordered, align 2
  store atomic i16 772, ptr addrspace(1) %a1 unordered, align 2
  store atomic i16 258, ptr addrspace(1) %b0 unordered, align 2
  store atomic i16 773, ptr addrspace(1) %b1 unordered, align 2
  %lb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %rb = getelementptr i8, ptr addrspace(1) %b, i32 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %lb, ptr addrspace(1) %rb, i64 8)
  %ne = icmp ne i32 %r, 0
  ret i1 %ne
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i1 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.memcmp
; CHECK-NOT: poison
; CHECK: ret i1 true

!java-method-compilation = !{}
