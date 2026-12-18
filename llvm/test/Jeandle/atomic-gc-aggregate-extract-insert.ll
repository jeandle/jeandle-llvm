; RUN: opt -passes=verify -disable-output %s
; RUN: opt -S -verify-each -passes='function(lower-atomic-oops)' %s | FileCheck %s
; RUN: opt -verify-each -passes='function(lower-atomic-oops),rewrite-statepoints-for-gc' -disable-output %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare void @safepoint()

; CHECK-LABEL: define ptr addrspace(1) @reinsert_witness(
; CHECK: %[[CX:.*]] = cmpxchg {{.*}} i64 {{.*}} monotonic monotonic
; CHECK: %[[BITS:.*]] = extractvalue { i64, i1 } %[[CX]], 0
; CHECK: %[[OLD:.*]] = inttoptr i64 %[[BITS]] to ptr addrspace(1)
; CHECK-NOT: insertvalue
; CHECK: ret ptr addrspace(1) %[[OLD]]
define ptr addrspace(1) @reinsert_witness(ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %new) gc "hotspotgc" {
  %cx = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %new monotonic monotonic, align 8
  %old = extractvalue {ptr addrspace(1), i1} %cx, 0
  %ins = insertvalue {ptr addrspace(1), i1} %cx, ptr addrspace(1) %old, 0
  %result = extractvalue {ptr addrspace(1), i1} %ins, 0
  ret ptr addrspace(1) %result
}

; CHECK-LABEL: define i1 @reinsert_success(
; CHECK: %[[CX:.*]] = cmpxchg weak {{.*}} i64 {{.*}} acquire acquire
; CHECK: %[[OK:.*]] = extractvalue { i64, i1 } %[[CX]], 1
; CHECK-NOT: insertvalue
; CHECK: ret i1 %[[OK]]
define i1 @reinsert_success(ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %new) gc "hotspotgc" {
  %cx = cmpxchg weak ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %new acquire acquire, align 8
  %ok = extractvalue {ptr addrspace(1), i1} %cx, 1
  %ins = insertvalue {ptr addrspace(1), i1} %cx, i1 %ok, 1
  %result = extractvalue {ptr addrspace(1), i1} %ins, 1
  ret i1 %result
}

; CHECK-LABEL: define ptr addrspace(3) @narrow_chain(
; CHECK: %[[CX:.*]] = cmpxchg {{.*}} i32 {{.*}} seq_cst seq_cst
; CHECK: %[[BITS:.*]] = extractvalue { i32, i1 } %[[CX]], 0
; CHECK: %[[OLD:.*]] = inttoptr i32 %[[BITS]] to ptr addrspace(3)
; CHECK: %[[OK:.*]] = extractvalue { i32, i1 } %[[CX]], 1
; CHECK-NOT: insertvalue
; CHECK: call void @safepoint()
; CHECK: select i1 %[[OK]], ptr addrspace(3) %[[OLD]], ptr addrspace(3) %expected
; CHECK: ret ptr addrspace(3)
define ptr addrspace(3) @narrow_chain(ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %new) gc "hotspotgc" {
  %cx = cmpxchg ptr addrspace(1) %slot, ptr addrspace(3) %expected, ptr addrspace(3) %new seq_cst seq_cst, align 4
  %old = extractvalue {ptr addrspace(3), i1} %cx, 0
  %ok = extractvalue {ptr addrspace(3), i1} %cx, 1
  %first = insertvalue {ptr addrspace(3), i1} %cx, ptr addrspace(3) %old, 0
  %again = extractvalue {ptr addrspace(3), i1} %first, 0
  %second = insertvalue {ptr addrspace(3), i1} %first, ptr addrspace(3) %again, 0
  %third = insertvalue {ptr addrspace(3), i1} %second, i1 %ok, 1
  %last = extractvalue {ptr addrspace(3), i1} %third, 0
  %success = extractvalue {ptr addrspace(3), i1} %third, 1
  call void @safepoint()
  %result = select i1 %success, ptr addrspace(3) %last, ptr addrspace(3) %expected
  ret ptr addrspace(3) %result
}

; CHECK-LABEL: define ptr addrspace(1) @loop_reinsert(
; CHECK: loop:
; CHECK: %p.old = phi ptr addrspace(1)
; CHECK: %p.success = phi i1
; CHECK-NOT: insertvalue
; CHECK: call void @safepoint()
; CHECK: ret ptr addrspace(1) %p.old
define ptr addrspace(1) @loop_reinsert(ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %new, i1 %again) gc "hotspotgc" {
entry:
  %cx = cmpxchg ptr addrspace(1) %slot, ptr addrspace(1) %expected, ptr addrspace(1) %new release monotonic, align 8
  br label %loop
loop:
  %p = phi {ptr addrspace(1), i1} [%cx, %entry], [%ins, %loop]
  %old = extractvalue {ptr addrspace(1), i1} %p, 0
  %ins = insertvalue {ptr addrspace(1), i1} %p, ptr addrspace(1) %old, 0
  %result = extractvalue {ptr addrspace(1), i1} %ins, 0
  call void @safepoint()
  br i1 %again, label %loop, label %exit
exit:
  ret ptr addrspace(1) %result
}
