; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/213_arraystorecheck_unknown_value_klass.cblog %s | FileCheck %s

; RUN: sed 's/GetKlassConstant 4444 = 4444/GetKlassConstant 4444 = 0/' %S/Inputs/213_arraystorecheck_unknown_value_klass.cblog > %t.cblog
; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%t.cblog %s | FileCheck %s --check-prefix=UNRECORDED

; An unknown, possibly null value needs only the virtual array's component klass.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1))

declare hotspotcc i1 @jeandle.check_nullable_value(ptr, ptr addrspace(1)) nounwind "gc-leaf-function"

declare i32 @__gxx_personality_v0(...)

define i1 @test_storecheck_unknown(ptr addrspace(1) %v) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %arr = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
            ptr inttoptr (i64 8888 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
         to label %n unwind label %u
n:
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v,
                                                    ptr addrspace(1) %arr)
  ret i1 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i1 @test_storecheck_unknown
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: @jeandle.array_store_check(
; CHECK: call hotspotcc i1 @jeandle.check_nullable_value(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %v)

; UNRECORDED-LABEL: define i1 @test_storecheck_unknown
; UNRECORDED: @jeandle.new_array(
; UNRECORDED: @jeandle.array_store_check(

!java-method-compilation = !{}
