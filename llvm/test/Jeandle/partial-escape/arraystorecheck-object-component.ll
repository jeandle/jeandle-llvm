; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/Inputs/arraystorecheck-object-component.cblog %s | FileCheck %s

; Every reference, null included, is an instance of a java.lang.Object
; component, whatever the stored value's type is: the value's type is not
; consulted and no subtype query is needed. The typed case enforces this
; through the callback log Inputs/arraystorecheck-object-component.cblog: the
; log has no entry about the value's klass (7777), so a query about that klass
; aborts the run. The untyped case covers a value that carries no type facts.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1))
declare hotspotcc i1 @jeandle.check_nullable_value(ptr, ptr addrspace(1)) nounwind "gc-leaf-function"

; CHECK-LABEL: define i1 @object_component_typed(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.array_store_check(
; CHECK-NOT: @jeandle.check_nullable_value(
; CHECK: ret i1 true
define i1 @object_component_typed(ptr addrspace(1) "java-klass"="7777" "java-klass-exact" %v) gc "hotspotgc" {
entry:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 9999 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; CHECK-LABEL: define i1 @object_component_untyped(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.array_store_check(
; CHECK-NOT: @jeandle.check_nullable_value(
; CHECK: ret i1 true
define i1 @object_component_untyped(ptr addrspace(1) %v) gc "hotspotgc" {
entry:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 9999 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

!java-method-compilation = !{}
