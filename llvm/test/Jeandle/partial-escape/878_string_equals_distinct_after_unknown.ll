; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/878_string_equals_distinct_after_unknown.cblog %s | FileCheck %s

; Two virtual byte[4] compared by jeandle.string_equals over 4 bytes. The
; first cell pair holds different runtime bytes (nothing provable), the
; second pair is the constants 1 and 5. The provably distinct pair settles
; the comparison as "not equal", so the call folds to 0 and both value
; arrays disappear.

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
  store atomic i8 5, ptr addrspace(1) %b1 unordered, align 1
  %r = call i32 @jeandle.string_equals(ptr addrspace(1) %a, ptr addrspace(1) %b, i32 4)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i32 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: call i32 @jeandle.string_equals
; CHECK-NOT: poison
; CHECK: ret i32 0

!java-method-compilation = !{}
