; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/Inputs/primitive-copy-windows.cblog %s | FileCheck %s

target datalayout = "e-p:64:64"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.reference_refers_to(ptr addrspace(1), ptr addrspace(1))
!java-method-compilation = !{}

; CHECK-LABEL: @fresh(
; CHECK-NOT: call
; CHECK: ret i32 0
define i32 @fresh(ptr addrspace(1) nonnull %ref) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %r = call hotspotcc i32 @jeandle.reference_refers_to(ptr addrspace(1) %ref, ptr addrspace(1) %a)
  ret i32 %r
}

; CHECK-LABEL: @published(
; CHECK: call void @publish
; CHECK: call hotspotcc i32 @jeandle.reference_refers_to
define i32 @published(ptr addrspace(1) nonnull %ref) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call void @publish(ptr addrspace(1) %a)
  %r = call hotspotcc i32 @jeandle.reference_refers_to(ptr addrspace(1) %ref, ptr addrspace(1) %a)
  ret i32 %r
}
declare void @publish(ptr addrspace(1))
