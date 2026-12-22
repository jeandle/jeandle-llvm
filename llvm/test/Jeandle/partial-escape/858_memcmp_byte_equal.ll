; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/858_memcmp_byte_equal.cblog %s | FileCheck %s

; Two virtual byte[4] with identical constant cells feed jeandle.memcmp over their whole payload; the comparison folds to equal (memcmp returns 0) and both allocations disappear.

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
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 1, ptr addrspace(1) %a0 unordered, align 1
  %a1 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 17
  store atomic i8 2, ptr addrspace(1) %a1 unordered, align 1
  %a2 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 18
  store atomic i8 3, ptr addrspace(1) %a2 unordered, align 1
  %a3 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 19
  store atomic i8 4, ptr addrspace(1) %a3 unordered, align 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  store atomic i8 1, ptr addrspace(1) %b0 unordered, align 1
  %b1 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 17
  store atomic i8 2, ptr addrspace(1) %b1 unordered, align 1
  %b2 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 18
  store atomic i8 3, ptr addrspace(1) %b2 unordered, align 1
  %b3 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 19
  store atomic i8 4, ptr addrspace(1) %b3 unordered, align 1
  %ll = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %lb = getelementptr i8, ptr addrspace(1) %a, i32 16
  %rb = getelementptr i8, ptr addrspace(1) %b, i32 16
  %m = mul i32 1, %ll
  %n = zext i32 %m to i64
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %lb, ptr addrspace(1) %rb, i64 %n)
  %ne = icmp ne i32 %r, 0
  ret i1 %ne
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i1 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.memcmp
; CHECK-NOT: jeandle.arraylength
; CHECK-NOT: poison
; CHECK: ret i1 false

!java-method-compilation = !{}
