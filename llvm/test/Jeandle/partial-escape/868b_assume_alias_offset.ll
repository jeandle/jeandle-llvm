; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/868b_assume_alias_offset.cblog %s | FileCheck %s

; A field store through a GEP on the jeandle.assume_java_type wrapper keeps
; its byte offset (8), so it updates the same field a later load through the
; original allocation reads.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1))

declare i32 @__gxx_personality_v0(...)

define i32 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
         ptr inttoptr (i64 5555 to ptr), i32 16, i1 false)
      to label %n unwind label %u
n:
  %a = call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o) #0
  %p = getelementptr inbounds i8, ptr addrspace(1) %a, i64 8
  store atomic i32 9, ptr addrspace(1) %p unordered, align 4
  %q = getelementptr inbounds i8, ptr addrspace(1) %o, i64 8
  %v = load atomic i32, ptr addrspace(1) %q unordered, align 4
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
; CHECK: ret i32 9

!java-method-compilation = !{}
