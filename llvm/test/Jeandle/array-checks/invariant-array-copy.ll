; RUN: opt -passes='jeandle-invariant-type-checks,jeandle-invariant-type-checks' -verify-each -S %s | FileCheck %s
; RUN: sed '/^store:/a\  call void @probe(i32 %i) "statepoint-id"="0"' %s | opt -passes=jeandle-invariant-type-checks -verify-each -S | FileCheck %s --check-prefix=ID
; RUN: opt -passes='loop-simplify,lcssa,jeandle-invariant-type-checks' -verify-each -S %s | FileCheck %s --check-prefix=ZERO
;
; A runtime S[] <: D[] test suffices for every element of S[]. A distinct
; D[] can still accept some elements, so the slow loop checks each store.
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1)) nounwind "gc-leaf-function"
declare hotspotcc ptr @jeandle.load_klass(ptr addrspace(1)) nounwind "gc-leaf-function"
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1)) nounwind "gc-leaf-function"
declare void @llvm.experimental.deoptimize.isVoid(...)
declare void @probe(i32)
declare void @sibling(i32)
declare hotspotcc i32 @jeandle.arraylength(ptr addrspace(1)) nounwind "gc-leaf-function"
!java-method-compilation = !{!2}
!2 = !{i1 true}
!0 = !{i32 12}
!1 = !{}

define void @copy(ptr addrspace(1) noundef nonnull %src, ptr addrspace(1) noundef nonnull %dst, i32 noundef %n) {
; ID-LABEL: define void @copy(
; ID-NOT: @jeandle.check_instanceof
; ID: call hotspotcc i1 @jeandle.array_store_check
; ID: call void @probe(i32 %i)
; ID-NOT: call void @probe
; ID: }
; CHECK-LABEL: define void @copy(
; CHECK: br i1 %enter, label %pre, label %exit
; CHECK: pre:
; CHECK: %[[K:.*]] = call hotspotcc ptr @jeandle.load_klass(ptr addrspace(1) {{.*}}%dst)
; CHECK: %[[OK:.*]] = call hotspotcc i1 @jeandle.check_instanceof(ptr %[[K]], ptr addrspace(1) {{.*}}%src)
; CHECK: br i1 %[[OK]], label %[[FAST:[a-zA-Z0-9._]+]], label %[[SLOW:[a-zA-Z0-9._]+]]
; CHECK-DAG: [[SLOW]]:
; CHECK-DAG: [[FAST]]:
; CHECK: loop.us:
; CHECK: load atomic ptr addrspace(3)
; CHECK-NOT: @jeandle.array_store_check
; CHECK: store atomic ptr addrspace(3)
; CHECK: loop:
; CHECK-NOT: @jeandle.check_instanceof
; CHECK: %ok = call hotspotcc i1 @jeandle.array_store_check
; CHECK: br i1 %ok, label %store, label %fail
; CHECK: store atomic ptr addrspace(3)
; CHECK: fail:
; CHECK: %[[I:.*]] = phi i32 [ %i, %loop ]
; CHECK: %[[V:.*]] = phi ptr addrspace(1) [ %oop, %loop ]
; CHECK: @llvm.experimental.deoptimize.isVoid() [ "deopt"(ptr addrspace(1) %dst, ptr addrspace(1) %[[V]], i32 %[[I]]) ]
; CHECK: call void @sibling(i32 %j)
; CHECK-NOT: call void @sibling
; CHECK: }
entry:
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %pre, label %exit
pre:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %src)
  %source = getelementptr inbounds i8, ptr addrspace(1) %src, i64 16
  %target = getelementptr inbounds i8, ptr addrspace(1) %dst, i64 16
  br label %loop
loop:
  %i = phi i32 [0, %pre], [%next, %store]
  %idx = zext i32 %i to i64
  %slot = getelementptr inbounds ptr addrspace(3), ptr addrspace(1) %source, i64 %idx
  %value = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4, !noundef !1, !jeandle.array.access !0
  %oop = addrspacecast ptr addrspace(3) %value to ptr addrspace(1)
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %oop, ptr addrspace(1) %dst)
  br i1 %ok, label %store, label %fail
store:
  %p = getelementptr inbounds ptr addrspace(3), ptr addrspace(1) %target, i64 %idx
  store atomic ptr addrspace(3) %value, ptr addrspace(1) %p unordered, align 4, !jeandle.array.access !0
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
fail:
  call void (...) @llvm.experimental.deoptimize.isVoid() [ "deopt"(ptr addrspace(1) %dst, ptr addrspace(1) %oop, i32 %i) ]
  ret void
exit:
  ; This independent loop cannot be cloned. The array copy still can.
  br label %other
other:
  %j = phi i32 [0, %exit], [%inc, %other]
  call void @sibling(i32 %j) "statepoint-id"="7"
  %inc = add i32 %j, 1
  %again = icmp slt i32 %inc, %n
  br i1 %again, label %other, label %done
done:
  ret void
}

; The same address shape without an aaload origin provides no type guarantee.
define void @untyped(ptr addrspace(1) noundef nonnull %src, ptr addrspace(1) noundef nonnull %dst) {
; CHECK-LABEL: define void @untyped(
; CHECK-NOT: @jeandle.check_instanceof
; CHECK: %ok = call hotspotcc i1 @jeandle.array_store_check
entry:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %src)
  %base = getelementptr inbounds i8, ptr addrspace(1) %src, i64 16
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  %next = add i32 %i, 1
  %slot = getelementptr inbounds ptr addrspace(3), ptr addrspace(1) %base, i32 %i
  %v = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4, !noundef !1
  %oop = addrspacecast ptr addrspace(3) %v to ptr addrspace(1)
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %oop, ptr addrspace(1) %dst)
  br i1 %ok, label %loop, label %exit
exit:
  ret void
}

; A zero-trip header edge must not pay the array compatibility guard. The
; source load is only reached on the body edge, so the original element check
; remains in place.
define void @zero_trip(ptr addrspace(1) noundef nonnull %src, ptr addrspace(1) noundef nonnull %dst, i32 noundef %n) {
; ZERO-LABEL: define void @zero_trip(
; ZERO-NOT: @jeandle.check_instanceof
; ZERO: %ok = call hotspotcc i1 @jeandle.array_store_check
entry:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %src)
  br label %header
header:
  %i = phi i32 [0, %entry], [%next, %store]
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %body, label %exit
body:
  %base = getelementptr inbounds i8, ptr addrspace(1) %src, i64 16
  %slot = getelementptr inbounds ptr addrspace(3), ptr addrspace(1) %base, i32 %i
  %value = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4, !noundef !1, !jeandle.array.access !0
  %oop = addrspacecast ptr addrspace(3) %value to ptr addrspace(1)
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %oop, ptr addrspace(1) %dst)
  br i1 %ok, label %store, label %fail
store:
  %p = getelementptr inbounds ptr addrspace(3), ptr addrspace(1) %dst, i32 %i
  store atomic ptr addrspace(3) %value, ptr addrspace(1) %p unordered, align 4, !jeandle.array.access !0
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %header, label %exit
fail:
  ret void
exit:
  ret void
}

; A varying receiver invalidates the guard even when the first one is known.
define void @changing(ptr addrspace(1) noundef nonnull %src, ptr addrspace(1) noundef nonnull %dst, ptr addrspace(1) noundef nonnull %other) {
; CHECK-LABEL: define void @changing(
; CHECK-NOT: @jeandle.check_instanceof
; CHECK: %ok = call hotspotcc i1 @jeandle.array_store_check
entry:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %src)
  %base = getelementptr inbounds i8, ptr addrspace(1) %src, i64 16
  br label %loop
loop:
  %d = phi ptr addrspace(1) [%dst, %entry], [%other, %loop]
  %i = phi i32 [0, %entry], [%next, %loop]
  %next = add i32 %i, 1
  %slot = getelementptr inbounds ptr addrspace(3), ptr addrspace(1) %base, i32 %i
  %v = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4, !noundef !1, !jeandle.array.access !0
  %oop = addrspacecast ptr addrspace(3) %v to ptr addrspace(1)
  %ok = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %oop, ptr addrspace(1) %d)
  br i1 %ok, label %loop, label %exit
exit:
  ret void
}
