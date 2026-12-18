; RUN: opt -passes='function(lower-atomic-oops),rewrite-statepoints-for-gc,verify' -S %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare void @safepoint()

define ptr addrspace(3) @loop(ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %value, i1 %flag) gc "hotspotgc" {
; CHECK-LABEL: define ptr addrspace(3) @loop(
; CHECK: cmpxchg weak volatile ptr addrspace(1) %slot, i32 {{.*}} acquire acquire, align 4
; CHECK: inttoptr i32
; CHECK: phi ptr addrspace(3)
; CHECK: phi i1
; CHECK: select i1 %flag, ptr addrspace(3)
; CHECK: freeze ptr addrspace(3)
; CHECK-NOT: phi { ptr addrspace(3), i1 }
; CHECK-NOT: insertvalue
; CHECK: gc.statepoint
; CHECK: gc.relocate.p3
; CHECK: ret ptr addrspace(3)
entry:
  %pair = cmpxchg weak volatile ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %value acquire acquire, align 4
  %initial = insertvalue {ptr addrspace(3), i1} poison, ptr addrspace(3) %value, 0
  %initial2 = insertvalue {ptr addrspace(3), i1} %initial, i1 true, 1
  br label %loop
loop:
  %p = phi {ptr addrspace(3), i1} [%pair, %entry], [%changed, %loop]
  %count = phi i32 [0, %entry], [%next, %loop]
  %selected = select i1 %flag, {ptr addrspace(3), i1} %p, {ptr addrspace(3), i1} %initial2
  %frozen = freeze {ptr addrspace(3), i1} %selected
  %changed = insertvalue {ptr addrspace(3), i1} %frozen, i1 false, 1
  %next = add i32 %count, 1
  %more = icmp ult i32 %next, 5
  br i1 %more, label %loop, label %exit
exit:
  call void @safepoint()
  %old = extractvalue {ptr addrspace(3), i1} %changed, 0
  ret ptr addrspace(3) %old
}
