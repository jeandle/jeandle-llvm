; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/876_memcmp_distinct_after_unknown.cblog %s | FileCheck %s

; The first cell pair holds two different runtime bytes, so neither equality
; nor difference is provable there; the second pair is the constants 1 and 5.
; One provably distinct pair settles bcmp's result as "not equal" no matter
; what the unknown cells hold, so the comparison folds to 1 and both
; allocations disappear.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)

declare i32 @__gxx_personality_v0(...)

define i1 @test(i8 %x, i8 %y) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 %x, ptr addrspace(1) %a0 unordered, align 1
  %a1 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 17
  store atomic i8 1, ptr addrspace(1) %a1 unordered, align 1
  %a2 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 18
  store atomic i8 2, ptr addrspace(1) %a2 unordered, align 1
  %a3 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 19
  store atomic i8 3, ptr addrspace(1) %a3 unordered, align 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  store atomic i8 %y, ptr addrspace(1) %b0 unordered, align 1
  %b1 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 17
  store atomic i8 5, ptr addrspace(1) %b1 unordered, align 1
  %b2 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 18
  store atomic i8 6, ptr addrspace(1) %b2 unordered, align 1
  %b3 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 19
  store atomic i8 7, ptr addrspace(1) %b3 unordered, align 1
  %lb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %rb = getelementptr i8, ptr addrspace(1) %b, i32 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %lb, ptr addrspace(1) %rb, i64 4)
  %eq = icmp eq i32 %r, 0
  ret i1 %eq
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i1 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.memcmp
; CHECK-NOT: poison
; CHECK: ret i1 false

!java-method-compilation = !{}
