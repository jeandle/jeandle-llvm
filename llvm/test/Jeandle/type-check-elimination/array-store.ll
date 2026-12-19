; RUN: opt -S -passes=type-check-elimination -verify-each -jeandle-vm-callback-log=%S/Inputs/array-store.cblog %s | FileCheck %s

declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1) nonnull) nounwind "gc-leaf-function"

define i1 @null_value(ptr addrspace(1) nonnull %array) {
; CHECK-LABEL: define i1 @null_value(
; CHECK-NEXT: ret i1 true
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) null, ptr addrspace(1) %array)
  ret i1 %ok
}

define i1 @exact_object_array(ptr addrspace(1) %value, ptr addrspace(1) nonnull "java-klass"="9" "java-klass-exact" %array) {
; CHECK-LABEL: define i1 @exact_object_array(
; CHECK-NEXT: ret i1 true
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  ret i1 %ok
}

define i1 @identified(ptr addrspace(1) nonnull %array) {
; CHECK-LABEL: define i1 @identified(
; CHECK: call hotspotcc i1 @jeandle.array_store_check
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) null, ptr addrspace(1) %array) "statepoint-id"="1"
  ret i1 %ok
}

; The value can be null. Its upper bound suffices for every non-null value.
define i1 @compatible(ptr addrspace(1) "java-klass"="5" %value, ptr addrspace(1) nonnull "java-klass"="8" "java-klass-exact" %array) {
; CHECK-LABEL: define i1 @compatible(
; CHECK-NEXT: ret i1 true
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  ret i1 %ok
}

define i1 @same_type(ptr addrspace(1) "java-klass"="4" "java-klass-exact" %value, ptr addrspace(1) nonnull "java-klass"="8" "java-klass-exact" %array) {
; CHECK-LABEL: define i1 @same_type(
; CHECK-NEXT: ret i1 true
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  ret i1 %ok
}

; A subtype of the declared array can reject a value of its declared component.
define i1 @covariant(ptr addrspace(1) "java-klass"="5" %value, ptr addrspace(1) nonnull "java-klass"="8" %array) {
; CHECK-LABEL: define i1 @covariant(
; CHECK: call hotspotcc i1 @jeandle.array_store_check
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  ret i1 %ok
}

; Even an incompatible class does not imply failure for a nullable value.
define i1 @incompatible(ptr addrspace(1) "java-klass"="6" "java-klass-exact" %value, ptr addrspace(1) nonnull "java-klass"="8" "java-klass-exact" %array) {
; CHECK-LABEL: define i1 @incompatible(
; CHECK: call hotspotcc i1 @jeandle.array_store_check
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  ret i1 %ok
}

define i1 @unknown_value(ptr addrspace(1) %value, ptr addrspace(1) nonnull "java-klass"="8" "java-klass-exact" %array) {
; CHECK-LABEL: define i1 @unknown_value(
; CHECK: call hotspotcc i1 @jeandle.array_store_check
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  ret i1 %ok
}

define i1 @missing_element(ptr addrspace(1) "java-klass"="5" %value, ptr addrspace(1) nonnull "java-klass"="7" "java-klass-exact" %array) {
; CHECK-LABEL: define i1 @missing_element(
; CHECK: call hotspotcc i1 @jeandle.array_store_check
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array)
  ret i1 %ok
}

define i1 @bundled(ptr addrspace(1) "java-klass"="5" %value, ptr addrspace(1) nonnull "java-klass"="8" "java-klass-exact" %array) {
; CHECK-LABEL: define i1 @bundled(
; CHECK: call hotspotcc i1 @jeandle.array_store_check{{.*}}"deopt"
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %value, ptr addrspace(1) %array) [ "deopt"(i32 7) ]
  ret i1 %ok
}

!java-method-compilation = !{}
