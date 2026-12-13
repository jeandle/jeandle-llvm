; RUN: opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine" -jeandle-vm-callback-log=%S/Inputs/arraystorecheck-value-facts.cblog %s | FileCheck %s
declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1)) nounwind "gc-leaf-function"

; Class 4444 extends 7777. A compatible bound preserves object identity.
; CHECK-LABEL: define i1 @upper_bound(
; CHECK-NOT: @jeandle.
; CHECK: ret i1 true
define i1 @upper_bound() gc "hotspotgc" {
  %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 4444 to ptr), i32 16, i1 false)
  %a = call hotspotcc "java-klass"="7777" ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %v)
  %same = icmp eq ptr addrspace(1) %v, %a
  ret i1 %same
}

; An exact marker cannot describe a proper subclass. Keep contradictory
; narrowing facts on the marker, without adding a virtual alias.
; CHECK-LABEL: define i1 @exact_superclass(
; CHECK: %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %a = call hotspotcc "java-klass"="7777" "java-klass-exact" ptr addrspace(1) @jeandle.assume_java_type
; CHECK: icmp eq
define i1 @exact_superclass() gc "hotspotgc" {
  %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 4444 to ptr), i32 16, i1 false)
  %a = call hotspotcc "java-klass"="7777" "java-klass-exact" ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %v)
  %same = icmp eq ptr addrspace(1) %v, %a
  ret i1 %same
}

; Materialize only on the conflicting path. The other arm still sees the
; scalar field stored before the branch.
; CHECK-LABEL: define i32 @contradiction(
; CHECK: %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK-NOT: store atomic
; CHECK: bad:
; CHECK: store atomic i32 %x
; CHECK: %a = call hotspotcc "java-klass"="4444" ptr addrspace(1) @jeandle.assume_java_type
; CHECK: %a_load = load atomic i32
; CHECK: ret i32 %a_load
; CHECK: good:
; CHECK-NEXT: ret i32 %x
define i32 @contradiction(i1 %c, i32 %x) gc "hotspotgc" {
  %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 7777 to ptr), i32 16, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %v, i64 12
  store atomic i32 %x, ptr addrspace(1) %p unordered, align 4
  br i1 %c, label %bad, label %good
bad:
  %a = call hotspotcc "java-klass"="4444" ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %v)
  %q = getelementptr i8, ptr addrspace(1) %a, i64 12
  %a_load = load atomic i32, ptr addrspace(1) %q unordered, align 4
  ret i32 %a_load
good:
  %v_load = load atomic i32, ptr addrspace(1) %p unordered, align 4
  ret i32 %v_load
}

!java-method-compilation = !{}
