; RUN: opt -passes=jeandle-initialized-array-loads -verify-each -S %s | FileCheck %s --check-prefix=FULL
; RUN: opt -passes=jeandle-initialized-array-loads -jeandle-optimize-checks=false -S %s | FileCheck %s --check-prefix=KEEP
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s --check-prefix=FULL
; RUN: sed 's/%odd, ptr addrspace(1) %oddslot/%odd, ptr addrspace(1) %first/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/label %write.tail, label %join/label %join, label %write.tail/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/label %header, label %bail/label %header, label %join/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare void @use(ptr addrspace(3))

define void @lookup(i32 noundef %n, i32 noundef %slot, i1 %continue,
                    ptr addrspace(3) noundef nonnull %even, ptr addrspace(3) noundef nonnull %odd) {
; FULL-LABEL: define void @lookup(
; FULL: %value = load {{.*}}!nonnull
; KEEP-LABEL: define void @lookup(
; KEEP: %value = load
; KEEP-NOT: !nonnull
; KEEP: call void @use
entry:
  %array = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 %n, i32 0, i32 16, i32 0, i1 false, i1 false)
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  br i1 %continue, label %header, label %bail
header:
  %i = phi i32 [ 0, %entry ], [ %next, %pair ]
  %j = or disjoint i32 %i, 1
  %have.pair = icmp slt i32 %j, %n
  br i1 %have.pair, label %pair, label %tail
pair:
  %ii = sext i32 %i to i64
  %first = getelementptr ptr addrspace(3), ptr addrspace(1) %base, i64 %ii
  store ptr addrspace(3) %even, ptr addrspace(1) %first, !jeandle.array.access !0
  %jj = sext i32 %j to i64
  %oddslot = getelementptr ptr addrspace(3), ptr addrspace(1) %base, i64 %jj
  store ptr addrspace(3) %odd, ptr addrspace(1) %oddslot, !jeandle.array.access !0
  %next = add i32 %i, 2
  br label %header
tail:
  %have.tail = icmp slt i32 %i, %n
  br i1 %have.tail, label %write.tail, label %join
write.tail:
  %tt = sext i32 %i to i64
  %last = getelementptr ptr addrspace(3), ptr addrspace(1) %base, i64 %tt
  store ptr addrspace(3) %even, ptr addrspace(1) %last, !jeandle.array.access !0
  br label %join
join:
  %valid = icmp ult i32 %slot, %n
  br i1 %valid, label %read, label %bail
read:
  %ss = sext i32 %slot to i64
  %address = getelementptr ptr addrspace(3), ptr addrspace(1) %base, i64 %ss
  %value = load ptr addrspace(3), ptr addrspace(1) %address, !jeandle.array.access !0
  call void @use(ptr addrspace(3) %value)
  ret void
bail:
  ret void
}

!java-method-compilation = !{}
!0 = !{}
