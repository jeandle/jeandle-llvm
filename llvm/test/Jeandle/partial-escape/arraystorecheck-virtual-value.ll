; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" %s | FileCheck %s

; A real reference array supplies its component klass on the non-null value path.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1))
declare hotspotcc i1 @jeandle.check_array_component(ptr, ptr addrspace(1)) nounwind "gc-leaf-function"
declare i32 @__gxx_personality_v0(...)

define i1 @test_value_leak_array_nonvirtual(ptr addrspace(1) %arr) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %v = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
            ptr inttoptr (i64 5555 to ptr), i32 16, i1 false)
       to label %n unwind label %u
n:
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v,
                                                    ptr addrspace(1) %arr)
  ret i1 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i1 @test_value_leak_array_nonvirtual
; CHECK-NOT: jeandle.new_instance
; CHECK-NOT: @jeandle.array_store_check(
; CHECK: call hotspotcc i1 @jeandle.check_array_component(ptr inttoptr (i64 5555 to ptr), ptr addrspace(1) %arr)

!java-method-compilation = !{}
