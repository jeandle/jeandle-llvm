; RUN: opt -S -verify-each -mcpu=haswell -passes='jeandle<O3>' %s | FileCheck %s
; RUN: opt -S -verify-each -mcpu=haswell -passes='jeandle<O3>' -jeandle-vectorize-unordered=false %s | FileCheck %s --check-prefix=OFF

; Preserve cross-iteration vectorization of adjacent unordered loads.
; CHECK-LABEL: define i32 @pair_sum(
; CHECK: vector.body:
; CHECK: load <{{[0-9]+}} x i32>
; CHECK: call i32 @llvm.vector.reduce.add.
; OFF-LABEL: define i32 @pair_sum(
; OFF-NOT: vector.body:
; OFF: load atomic i32
; OFF: load atomic i32
target triple = "x86_64-unknown-linux-gnu"

define i32 @pair_sum(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %s = phi i32 [ 0, %entry ], [ %sum, %loop ]
  %p = getelementptr inbounds i32, ptr addrspace(1) %a, i64 %i
  %q = getelementptr inbounds i32, ptr addrspace(1) %p, i64 1
  %x = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %y = load atomic i32, ptr addrspace(1) %q unordered, align 4
  %pair = add i32 %x, %y
  %sum = add i32 %s, %pair
  %inc = add nuw i64 %i, 2
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  %result = phi i32 [ %sum, %loop ]
  ret i32 %result
}
