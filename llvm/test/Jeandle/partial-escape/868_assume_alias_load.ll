; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/868_assume_alias_load.cblog %s | FileCheck %s

; jeandle.assume_java_type is an identity wrapper (its body is `ret %oop`)
; that only narrows the static type. A virtual object passing through it
; keeps its identity: the field load through the wrapper folds, the wrapper
; is replaced by its argument and the allocation disappears.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1))

declare i32 @__gxx_personality_v0(...)

define i32 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
         ptr inttoptr (i64 5555 to ptr), i32 16, i1 false)
      to label %n unwind label %u
n:
  %slot = getelementptr inbounds i8, ptr addrspace(1) %o, i64 8
  store atomic i32 7, ptr addrspace(1) %slot unordered, align 4
  %a = call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o) #0
  %p = getelementptr inbounds i8, ptr addrspace(1) %a, i64 8
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  ret i32 %v
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

attributes #0 = { "java-klass"="5555" }

; CHECK-LABEL: define i32 @test
; CHECK-NOT: jeandle.new_instance
; CHECK-NOT: jeandle.assume_java_type
; CHECK-NOT: poison
; CHECK: ret i32 7

!java-method-compilation = !{}
