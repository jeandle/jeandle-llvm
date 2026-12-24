; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/861_memcmp_packed_group.cblog %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@VMOptions.UseCompressedOops = constant i1 true

; Two virtual byte[8] are each initialized by one i64 store (a packed primitive group); the per-byte cells fold out of the group constant and jeandle.memcmp folds to equal.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)

declare i32 @__gxx_personality_v0(...)

define i1 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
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
  store i64 72623859790382856, ptr addrspace(1) %pb, align 8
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
; CHECK-NOT: poison
; CHECK: ret i1 false

!java-method-compilation = !{}
