; RUN: opt -S -verify-each -passes='java-operation-lower<phase=1>,function(dce)' %s | FileCheck %s

; A CPUOrder protects a specific referent read against commoning across
; safepoints. Only a live comparison needs that read and ordering.
define hotspotcc i32 @jeandle.reference_refers_to(ptr addrspace(1) %ref, ptr addrspace(1) %obj) "lower-phase"="1" {
  %value = load atomic ptr addrspace(1), ptr addrspace(1) %ref unordered, align 8
  fence syncscope("singlethread") seq_cst
  %same = icmp eq ptr addrspace(1) %value, %obj
  %r = zext i1 %same to i32
  ret i32 %r
}

; CHECK-LABEL: @unused(
; CHECK-NEXT: ret void
define void @unused(ptr addrspace(1) %ref, ptr addrspace(1) %obj) {
  %r = call hotspotcc i32 @jeandle.reference_refers_to(ptr addrspace(1) %ref, ptr addrspace(1) %obj)
  ret void
}

; CHECK-LABEL: @live(
; CHECK: load atomic
; CHECK: fence syncscope("singlethread") seq_cst
; CHECK: icmp eq
; CHECK: ret i32
define i32 @live(ptr addrspace(1) %ref, ptr addrspace(1) %obj) {
  %r = call hotspotcc i32 @jeandle.reference_refers_to(ptr addrspace(1) %ref, ptr addrspace(1) %obj)
  ret i32 %r
}
