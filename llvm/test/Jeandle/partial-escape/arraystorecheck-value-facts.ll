; RUN: opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/arraystorecheck-value-facts.cblog %s | FileCheck %s

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1))
declare hotspotcc i1 @jeandle.check_nullable_value(ptr, ptr addrspace(1)) nounwind "gc-leaf-function"
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1) nonnull)

; An exact value type disjoint from the component class admits only null.
; CHECK-LABEL: define i1 @nullable_exact(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.array_store_check(
; CHECK-NOT: @jeandle.check_nullable_value(
; CHECK: icmp eq ptr addrspace(1) %v, null
; CHECK: ret i1
define i1 @nullable_exact(ptr addrspace(1) "java-klass"="7777" "java-klass-exact" %v) gc "hotspotgc" {
entry:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 8888 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; CHECK-LABEL: define i1 @nonnull_exact(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.array_store_check(
; CHECK: ret i1 false
define i1 @nonnull_exact(ptr addrspace(1) nonnull "java-klass"="7777" "java-klass-exact" %v) gc "hotspotgc" {
entry:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 8888 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; CHECK-LABEL: define i1 @nonnull_upper_bound(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.array_store_check(
; CHECK: call hotspotcc i1 @jeandle.check_nullable_value(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %v)
define i1 @nonnull_upper_bound(ptr addrspace(1) nonnull "java-klass"="7777" %v) gc "hotspotgc" {
entry:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 8888 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; CHECK-LABEL: define i1 @guarded(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.array_store_check(
; CHECK: ret i1 true
define i1 @guarded(ptr addrspace(1) nonnull %v) gc "hotspotgc" {
entry:
  %ok = call hotspotcc i1 @jeandle.check_instanceof(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %v)
  br i1 %ok, label %store, label %skip
skip:
  ret i1 false
store:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 8888 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; Even a subclass of 6666 cannot be a 4444.
; CHECK-LABEL: define i1 @nullable_unrelated(
; CHECK-NOT: @jeandle.
; CHECK: [[NULL:%.*]] = icmp eq ptr addrspace(1) %v, null
; CHECK-NEXT: ret i1 [[NULL]]
define i1 @nullable_unrelated(ptr addrspace(1) "java-klass"="6666" %v) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 8888 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

; The failure edge excludes the component type without a positive type bound.
; CHECK-LABEL: define i1 @excluded(
; CHECK: call hotspotcc i1 @jeandle.check_instanceof
; CHECK: store:
; CHECK-NOT: @jeandle.
; CHECK: ret i1 false
define i1 @excluded(ptr addrspace(1) nonnull %v) gc "hotspotgc" {
  %ok = call hotspotcc i1 @jeandle.check_instanceof(ptr inttoptr (i64 4444 to ptr), ptr addrspace(1) %v)
  br i1 %ok, label %skip, label %store
skip:
  ret i1 true
store:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 8888 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  ret i1 %r
}

!java-method-compilation = !{}
