; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes=gvn -S %s | FileCheck %s
; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes='early-cse<memssa>' -S %s | FileCheck %s

; Either predicate may update a Klass cache. Neither writes to a Java field.
declare hotspotcc i1 @jeandle.check_nullable_value(ptr readonly captures(address), ptr addrspace(1) readonly captures(address_is_null)) memory(readwrite, argmem: read, inaccessiblemem: none) #0
declare hotspotcc i1 @jeandle.check_array_component(ptr captures(address), ptr addrspace(1) readonly nocapture) memory(read, argmem: readwrite) #0

; CHECK-LABEL: @nullable(
; CHECK: %a = load atomic i32
; CHECK: call hotspotcc i1 @jeandle.check_nullable_value
; CHECK-NOT: load atomic i32
; CHECK: %c = add i32 %a, %a
define hotspotcc i32 @nullable(ptr addrspace(1) "java-klass"="1" %o, ptr %k, ptr addrspace(1) %v) "java-method"="1" {
  %p = getelementptr inbounds i8, ptr addrspace(1) %o, i64 16
  %a = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %ok = call hotspotcc i1 @jeandle.check_nullable_value(ptr %k, ptr addrspace(1) %v)
  %b = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %c = add i32 %a, %b
  ret i32 %c
}

; CHECK-LABEL: @component(
; CHECK: %a = load atomic i32
; CHECK: call hotspotcc i1 @jeandle.check_array_component
; CHECK-NOT: load atomic i32
; CHECK: %c = add i32 %a, %a
define hotspotcc i32 @component(ptr addrspace(1) "java-klass"="1" %o, ptr %k, ptr addrspace(1) %v) "java-method"="1" {
  %p = getelementptr inbounds i8, ptr addrspace(1) %o, i64 16
  %a = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %ok = call hotspotcc i1 @jeandle.check_array_component(ptr %k, ptr addrspace(1) %v)
  %b = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %c = add i32 %a, %b
  ret i32 %c
}

; CHECK-LABEL: @cache(
; CHECK: %a = load atomic ptr
; CHECK: call hotspotcc i1 @jeandle.check_array_component
; CHECK: %b = load atomic ptr
; CHECK: icmp eq ptr %a, %b
define hotspotcc i1 @cache(ptr %k, ptr addrspace(1) %v) "java-method"="1" {
  %p = getelementptr inbounds i8, ptr %k, i64 24
  %a = load atomic ptr, ptr %p unordered, align 8
  %ok = call hotspotcc i1 @jeandle.check_array_component(ptr %k, ptr addrspace(1) %v)
  %b = load atomic ptr, ptr %p unordered, align 8
  %c = icmp eq ptr %a, %b
  ret i1 %c
}

attributes #0 = { nounwind "gc-leaf-function" "jeandle-java-heap-write"="none" }
