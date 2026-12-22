; REQUIRES: x86-registered-target || aarch64-registered-target || riscv-registered-target
; RUN: %if x86-registered-target %{ opt -S -verify-each -mtriple=x86_64 -mcpu=haswell -passes=loop-vectorize %s | FileCheck %s --implicit-check-not='x ptr addrspace' --implicit-check-not=gather --implicit-check-not=scatter %}
; RUN: %if x86-registered-target %{ opt -S -verify-each -mtriple=x86_64 -mcpu=haswell -passes='jeandle<O3>' %s | FileCheck %s --implicit-check-not='x ptr addrspace' --implicit-check-not=gather --implicit-check-not=scatter %}
; RUN: %if aarch64-registered-target %{ opt -S -verify-each -mtriple=aarch64 -mattr=+neon,-sve2,-sve -passes=loop-vectorize %s | FileCheck %s --implicit-check-not='x ptr addrspace' --implicit-check-not=gather --implicit-check-not=scatter %}
; RUN: %if aarch64-registered-target %{ opt -S -verify-each -mtriple=aarch64 -mattr=+neon,-sve2,-sve -passes='jeandle<O3>' %s | FileCheck %s --implicit-check-not='x ptr addrspace' --implicit-check-not=gather --implicit-check-not=scatter %}
; RUN: %if riscv-registered-target %{ opt -S -verify-each -mtriple=riscv64 -mattr=+m,+a,+f,+d,+v,+zvl256b,-zvl32b -passes='jeandle<O3>' %s | FileCheck %s --check-prefix=SCALAR --implicit-check-not=vector.body --implicit-check-not='load <' %}
; RUN: %if x86-registered-target %{ opt -S -verify-each -mtriple=x86_64 -mcpu=haswell -passes=loop-vectorize -jeandle-vectorize-unordered=false %s | FileCheck %s --check-prefix=SCALAR --implicit-check-not=vector.body --implicit-check-not='load <' %}
; RUN: %if x86-registered-target %{ sed 's/ atomic / /g;s/ unordered,/,/g' %s | opt -S -verify-each -mtriple=x86_64 -mcpu=haswell -passes=loop-vectorize -jeandle-vectorize-unordered=false | FileCheck %s --implicit-check-not='x ptr addrspace' %}

; CHECK-LABEL: define void @update(
; CHECK: vector.body:
; CHECK: [[V:%.*]] = load <[[N:[0-9]+]] x i32>, ptr addrspace(1) [[P:%[^,]+]],
; CHECK: [[S:%.*]] = add <[[N]] x i32> [[V]],
; CHECK: store <[[N]] x i32> [[S]], ptr addrspace(1) [[P]],
; SCALAR-LABEL: define void @update(
; SCALAR: load atomic i32
; SCALAR: store atomic i32
define void @update(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %q, %loop ]
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %s = add i32 %v, 3
  store atomic i32 %s, ptr addrspace(1) %p unordered, align 4
  %q = getelementptr inbounds i32, ptr addrspace(1) %p, i64 1
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; The pre-decremented pointer feeds both the load and the backedge.
; CHECK-LABEL: define i32 @reverse_sum(
; CHECK: vector.body:
; CHECK: load <{{[0-9]+}} x i32>, ptr addrspace(1)
; CHECK: @llvm.vector.reduce.add.
; SCALAR-LABEL: define i32 @reverse_sum(
; SCALAR: load atomic i32
define i32 @reverse_sum(ptr addrspace(1) %end, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = phi ptr addrspace(1) [ %q, %loop ], [ %end, %entry ]
  %sum = phi i32 [ 0, %entry ], [ %s, %loop ]
  %q = getelementptr inbounds i8, ptr addrspace(1) %p, i64 -4
  %v = load atomic i32, ptr addrspace(1) %q unordered, align 4
  %s = add i32 %v, %sum
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %s
}

; CHECK-LABEL: define void @two_arrays(
; CHECK: [[DIFF:%.*]] = sub i64
; CHECK: icmp ult i64 [[DIFF]],
; CHECK: vector.body:
; CHECK: load <{{[0-9]+}} x i32>, ptr addrspace(1)
; CHECK: store <{{[0-9]+}} x i32> {{.*}}, ptr addrspace(1)
; SCALAR-LABEL: define void @two_arrays(
; SCALAR: load atomic i32
; SCALAR: store atomic i32
define void @two_arrays(ptr addrspace(1) %a, ptr addrspace(1) %b, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %src = phi ptr addrspace(1) [ %a, %entry ], [ %snext, %loop ]
  %dst = phi ptr addrspace(1) [ %b, %entry ], [ %dnext, %loop ]
  %v = load atomic i32, ptr addrspace(1) %src unordered, align 4
  %s = add i32 %v, 3
  store atomic i32 %s, ptr addrspace(1) %dst unordered, align 4
  %snext = getelementptr inbounds i8, ptr addrspace(1) %src, i64 4
  %dnext = getelementptr inbounds i32, ptr addrspace(1) %dst, i64 1
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}
