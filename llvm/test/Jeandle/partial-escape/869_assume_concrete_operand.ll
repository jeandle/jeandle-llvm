; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/869_assume_concrete_operand.cblog %s | FileCheck %s

; The wrapper's argument is a concrete parameter: nothing is virtual, PEA
; neither replaces the call nor touches the load through it.

declare hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1))

define i32 @test(ptr addrspace(1) %arg) gc "hotspotgc" {
entry:
  %a = call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %arg) #0
  %p = getelementptr inbounds i8, ptr addrspace(1) %a, i64 8
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  ret i32 %v
}

attributes #0 = { "java-klass"="5555" }

; CHECK-LABEL: define i32 @test
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %arg)
; CHECK: load atomic i32, ptr addrspace(1) %p
; CHECK: ret i32 %v

!java-method-compilation = !{}
