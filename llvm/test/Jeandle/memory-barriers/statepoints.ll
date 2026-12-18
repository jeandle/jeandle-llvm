; RUN: opt -S -passes='java-operation-lower<phase=1>,default<O3>,rewrite-statepoints-for-gc' -verify-each %s | FileCheck %s
;
; A compiler barrier always returns without safepointing. Only the following
; Java call needs a statepoint and relocation of the live object.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare hotspotcc void @jeandle.membar_acquire()
declare void @safepoint()

define ptr addrspace(1) @read_oop(ptr addrspace(1) %slot) gc "hotspotgc" {
; CHECK-LABEL: @read_oop(
; CHECK: %item = load atomic ptr addrspace(1)
; CHECK-NEXT: call void asm sideeffect "", "~{memory}"() #[[ATTR:[0-9]+]]
; CHECK-NEXT: fence acquire
; CHECK-NEXT: [[SP:%.*]] = {{.*}}call token {{.*}}@llvm.experimental.gc.statepoint{{.*}}@safepoint
; CHECK-SAME: "gc-live"(ptr addrspace(1) %item)
; CHECK-NEXT: [[LIVE:%.*]] = call {{.*}}@llvm.experimental.gc.relocate.p1(token [[SP]], i32 0, i32 0)
; CHECK-NEXT: ret ptr addrspace(1) [[LIVE]]
  %item = load atomic ptr addrspace(1), ptr addrspace(1) %slot unordered, align 8
  call hotspotcc void @jeandle.membar_acquire()
  call void @safepoint()
  ret ptr addrspace(1) %item
}

; CHECK: attributes #[[ATTR]] = { {{.*}}nounwind{{.*}}willreturn{{.*}}"gc-leaf-function"
