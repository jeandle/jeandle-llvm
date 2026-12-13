; RUN: opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/arraystorecheck-value-facts.cblog %s | FileCheck %s --check-prefix=PEA
; RUN: opt -S -verify-each -passes=partial-escape-iterative -jeandle-pea-iterations=3 -jeandle-vm-callback-log=%S/Inputs/arraystorecheck-value-facts.cblog %s | FileCheck %s --check-prefix=ITER
; RUN: opt -S -verify-each -passes=type-check-elimination -jeandle-vm-callback-log=%S/Inputs/arraystorecheck-value-facts.cblog %s | FileCheck %s --check-prefix=TCE

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1))
declare hotspotcc i1 @jeandle.check_nullable_value(ptr, ptr addrspace(1)) nounwind "gc-leaf-function"
declare hotspotcc i1 @jeandle.check_array_component(ptr, ptr addrspace(1)) nounwind "gc-leaf-function"
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1) nonnull)

; The instanceof fold exposes a single allocation through a mixed select.
; Check the intermediate predicate and its elimination on the next iteration.
; PEA-LABEL: define i1 @later_value(
; PEA: %obj = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; PEA: call hotspotcc i1 @jeandle.check_nullable_value
; ITER-LABEL: define i1 @later_value(
; ITER-NOT: @jeandle.
; ITER: ret i1 false
define i1 @later_value(ptr addrspace(1) %other) gc "hotspotgc" {
  %guard = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 4444 to ptr), i32 16, i1 false)
  %flag = call hotspotcc i1 @jeandle.check_instanceof(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %guard)
  %obj = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 7777 to ptr), i32 16, i1 false)
  %v = select i1 %flag, ptr addrspace(1) %obj, ptr addrspace(1) %other
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 8888 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; PEA-LABEL: define i1 @later_array(
; PEA: %arr = call hotspotcc ptr addrspace(1) @jeandle.new_array
; PEA: call hotspotcc i1 @jeandle.check_array_component
; ITER-LABEL: define i1 @later_array(
; ITER-NOT: @jeandle.
; ITER: ret i1 true
define i1 @later_array(ptr addrspace(1) %other) gc "hotspotgc" {
  %guard = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 4444 to ptr), i32 16, i1 false)
  %flag = call hotspotcc i1 @jeandle.check_instanceof(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %guard)
  %arr = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 8888 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %a = select i1 %flag, ptr addrspace(1) %arr, ptr addrspace(1) %other
  %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 4444 to ptr), i32 16, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; PEA-LABEL: define i1 @exact_array(
; PEA-NOT: @jeandle.
; PEA: ret i1 false
define i1 @exact_array(ptr addrspace(1) nonnull "java-klass"="8888" "java-klass-exact" %a) gc "hotspotgc" {
  %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 7777 to ptr), i32 16, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; A covariant runtime component may be narrower than the declared one.
; PEA-LABEL: define i1 @covariant_array(
; PEA-NOT: @jeandle.new_instance
; PEA: call hotspotcc i1 @jeandle.check_array_component(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %a)
define i1 @covariant_array(ptr addrspace(1) nonnull "java-klass"="8888" %a) gc "hotspotgc" {
  %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 4444 to ptr), i32 16, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; TCE-LABEL: define i1 @nullable_disjoint(
; TCE-NOT: @jeandle.
; TCE: [[ISNULL:%.*]] = icmp eq ptr addrspace(1) %v, null
; TCE-NEXT: ret i1 [[ISNULL]]
define i1 @nullable_disjoint(ptr addrspace(1) "java-klass"="6666" %v) {
  %r = call hotspotcc i1 @jeandle.check_nullable_value(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %v)
  ret i1 %r
}

; TCE-LABEL: define i1 @nullable_subtype(
; TCE-NOT: @jeandle.
; TCE: ret i1 true
define i1 @nullable_subtype(ptr addrspace(1) "java-klass"="4444" %v) {
  %r = call hotspotcc i1 @jeandle.check_nullable_value(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %v)
  ret i1 %r
}

; TCE-LABEL: define i1 @nonnull_disjoint(
; TCE-NOT: @jeandle.
; TCE: ret i1 false
define i1 @nonnull_disjoint(ptr addrspace(1) nonnull "java-klass"="6666" %v) {
  %r = call hotspotcc i1 @jeandle.check_nullable_value(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %v)
  ret i1 %r
}

; TCE-LABEL: define i1 @known_component(
; TCE-NOT: @jeandle.
; TCE: ret i1 false
define i1 @known_component(ptr addrspace(1) nonnull "java-klass"="8888" "java-klass-exact" %a) {
  %r = call hotspotcc i1 @jeandle.check_array_component(ptr inttoptr (i64 7777 to ptr), ptr addrspace(1) %a)
  ret i1 %r
}

; TCE-LABEL: define i1 @unknown_component(
; TCE: call hotspotcc i1 @jeandle.check_array_component
define i1 @unknown_component(ptr addrspace(1) nonnull "java-klass"="8888" %a) {
  %r = call hotspotcc i1 @jeandle.check_array_component(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %a)
  ret i1 %r
}

; TCE-LABEL: define i1 @nullable_array(
; TCE: call hotspotcc i1 @jeandle.check_array_component
define i1 @nullable_array(ptr addrspace(1) "java-klass"="8888" "java-klass-exact" %a) {
  %r = call hotspotcc i1 @jeandle.check_array_component(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %a)
  ret i1 %r
}

; PEA-LABEL: define i1 @with_bundle(
; PEA: %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance
; PEA: call hotspotcc i1 @jeandle.check_nullable_value({{.*}}%v) [ "deopt"(i32 1) ]
; TCE-LABEL: define i1 @with_bundle(
; TCE: call hotspotcc i1 @jeandle.check_nullable_value({{.*}}%v) [ "deopt"(i32 1) ]
define i1 @with_bundle() gc "hotspotgc" {
  %v = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 4444 to ptr), i32 16, i1 false)
  %r = call hotspotcc i1 @jeandle.check_nullable_value(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %v) [ "deopt"(i32 1) ]
  ret i1 %r
}

!java-method-compilation = !{}
