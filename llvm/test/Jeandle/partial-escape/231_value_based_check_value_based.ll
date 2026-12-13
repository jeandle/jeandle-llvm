; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/231_value_based_check_value_based.cblog %s | FileCheck %s

; Querying the diagnostic bit does not by itself require an oop.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc i1 @jeandle.check_if_value_based(ptr addrspace(1))
declare void @sink(i1)
declare void @diagnose(ptr addrspace(1))

declare i32 @__gxx_personality_v0(...)

define void @test_value_based_is_vb() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
            ptr inttoptr (i64 7777 to ptr), i32 16, i1 false)
       to label %n unwind label %u
n:
  %r = call hotspotcc i1 @jeandle.check_if_value_based(ptr addrspace(1) %o)
  call void @sink(i1 %r)
  ret void
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define void @test_value_based_is_vb
; CHECK-NOT: jeandle.new_instance
; CHECK-NOT: jeandle.check_if_value_based
; CHECK: call void @sink(i1 true)

define void @diagnostic_receiver(i32 %x) gc "hotspotgc" {
entry:
  %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 7777 to ptr), i32 24, i1 false)
  %field = getelementptr i8, ptr addrspace(1) %o, i64 16
  store atomic i32 %x, ptr addrspace(1) %field unordered, align 4
  %check = call hotspotcc i1 @jeandle.check_if_value_based(ptr addrspace(1) %o)
  br i1 %check, label %slow, label %end
slow:
  call void @diagnose(ptr addrspace(1) %o)
  br label %end
end:
  ret void
}

; CHECK-LABEL: define void @diagnostic_receiver
; CHECK: %o = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK-NOT: jeandle.check_if_value_based
; CHECK: store atomic i32 %x
; CHECK: call void @diagnose(ptr addrspace(1) %o)

!java-method-compilation = !{}
