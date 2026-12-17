; RUN: opt -S -passes='loop-simplify,lcssa,jeandle-invariant-type-checks' -verify-each %s | FileCheck %s --check-prefix=TYPE
; RUN: sed '/^store:/a\  call void @effect(i32 %i) "statepoint-id"="41"' %s | opt -S -passes='loop-simplify,lcssa,jeandle-invariant-type-checks' -verify-each | FileCheck %s --check-prefix=LOCAL
; RUN: sed '/^  %ok = call i1 @jeandle.array_store_check/s/$/ "statepoint-id"="40"/' %s | opt -S -passes='loop-simplify,lcssa,jeandle-invariant-type-checks' -verify-each | FileCheck %s --check-prefix=PIN
; RUN: opt -S -passes=jeandle-check-optimization -verify-each %s | FileCheck %s --check-prefix=RANGE

declare i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1)) nounwind "gc-leaf-function"
declare void @effect(i32)
declare void @llvm.assume(i1)

; An unrelated call site must not pin the first loop's invariant predicate.
; The second loop has its own invariant branch but cannot be duplicated.
; Even a call in the first loop permits motion without loop cloning.
define void @stores(ptr addrspace(1) noundef nonnull %a, ptr addrspace(1) noundef %v, i32 noundef %n, i1 %flag) {
; PIN-LABEL: define void @stores(
; PIN: loop:
; PIN: %ok = call i1 @jeandle.array_store_check
; LOCAL-LABEL: define void @stores(
; LOCAL: entry:
; LOCAL-NEXT: %ok = call i1 @jeandle.array_store_check
; LOCAL: call void @effect(i32 %i)
; LOCAL-NOT: call void @effect
; LOCAL: call void @effect(i32 %j)
; LOCAL-NOT: call void @effect
; LOCAL: }
; TYPE-LABEL: define void @stores(
; TYPE: entry:
; TYPE-NEXT: %ok = call i1 @jeandle.array_store_check
; TYPE-NOT: @jeandle.array_store_check
; TYPE: store ptr addrspace(1)
; TYPE: call void @effect(i32
; TYPE-NOT: call void @effect
; TYPE: }
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %store]
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %a)
  br i1 %ok, label %store, label %exit
store:
  %p = getelementptr ptr addrspace(1), ptr addrspace(1) %a, i32 %i
  store ptr addrspace(1) %v, ptr addrspace(1) %p
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %sibling
sibling:
  %j = phi i32 [0, %store], [%inc, %latch]
  call void @effect(i32 %j) "statepoint-id"="42"
  br i1 %flag, label %write, label %latch
write:
  store volatile ptr addrspace(1) %v, ptr addrspace(1) %a
  br label %latch
latch:
  %inc = add i32 %j, 1
  %again = icmp slt i32 %inc, %n
  br i1 %again, label %sibling, label %exit
exit:
  ret void
}

; Only the first range check can be split into main and checked suffix.
define i32 @ranges(ptr %in, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %len) {
; RANGE-LABEL: define i32 @ranges(
; RANGE-NOT: call void @effect
; RANGE: call void @effect(i32 %j)
; RANGE-NOT: call void @effect
; RANGE: %x.postloop = load volatile i32
; RANGE-NOT: call void @effect
; RANGE: }
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %loop, label %empty
empty:
  ret i32 -1
loop:
  %i = phi i32 [0, %entry], [%next, %body]
  %x = load volatile i32, ptr %in
  %valid = icmp ult i32 %x, 8
  call void @llvm.assume(i1 %valid)
  %ok = icmp ult i32 %i, %len, !jeandle.range.check !1
  br i1 %ok, label %body, label %fail, !jeandle.range.check !1, !prof !0
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %sibling, !prof !0
fail:
  ret i32 %i
sibling:
  %j = phi i32 [0, %body], [%inc, %latch]
  call void @effect(i32 %j) "statepoint-id"="43"
  %safe = icmp ult i32 %j, %len, !jeandle.range.check !1
  br i1 %safe, label %latch, label %bad, !jeandle.range.check !1, !prof !0
bad:
  ret i32 %j
latch:
  %inc = add i32 %j, 1
  %again = icmp slt i32 %inc, %limit
  br i1 %again, label %sibling, label %exit, !prof !0
exit:
  ret i32 %inc
}

!java-method-compilation = !{}
!0 = !{!"branch_weights", i32 127, i32 1}
!1 = !{i32 7}
