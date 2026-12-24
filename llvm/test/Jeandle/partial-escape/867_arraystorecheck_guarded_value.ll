; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/867_arraystorecheck_guarded_value.cblog %s | FileCheck %s

; A value with no static type information passes a jeandle.check_instanceof
; guard for klass 5555 before an aastore into a virtual Number[] (element
; klass 4444). The guard-derived type on the taken edge proves 5555 assignable
; to 4444, so the store check folds to true and the array stays virtual.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1))

declare i32 @__gxx_personality_v0(...)

define i1 @test(ptr addrspace(1) %v) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %arr = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
           ptr inttoptr (i64 8888 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
        to label %n unwind label %u
n:
  %c = call hotspotcc i1 @jeandle.check_instanceof(ptr inttoptr (i64 5555 to ptr), ptr addrspace(1) %v)
  br i1 %c, label %ok, label %out
ok:
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %arr)
  ret i1 %r
out:
  ret i1 false
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i1 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.array_store_check
; CHECK: ok:
; CHECK-NEXT: ret i1 true

!java-method-compilation = !{}
