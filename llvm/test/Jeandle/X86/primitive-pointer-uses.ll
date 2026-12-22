; RUN: opt -S -verify-each -mcpu=haswell -passes=loop-vectorize %s | FileCheck %s --implicit-check-not=vector.body --implicit-check-not='x ptr addrspace'
; RUN: opt -S -verify-each -mcpu=haswell -force-vector-width=4 -passes=loop-vectorize %s | FileCheck %s --implicit-check-not=vector.body --implicit-check-not='x ptr addrspace'
; RUN: sed -n '/^define void @update(/,/^}/p' %S/../primitive-pointer-induction.ll > %t.ll
; RUN: sed 's/addrspace(1)/addrspace(3)/g;s/@update/@narrow/' %t.ll > %t-negative.ll
; RUN: sed 's/i64 1$/i64 2/;s/@update/@stride/' %t.ll >> %t-negative.ll
; RUN: sed 's/i64 1$/i64 %n/;s/@update/@variable/' %t.ll >> %t-negative.ll
; RUN: sed 's/@update/@compare/;s/  %%inc =/  %%test = icmp eq ptr addrspace(1) %%p, null\n&/' %t.ll >> %t-negative.ll
; RUN: sed 's/@update/@cast/;s/  %%inc =/  %%addr = ptrtoint ptr addrspace(1) %%q to i64\n&/' %t.ll >> %t-negative.ll
; RUN: sed 's/@update/@select/;s/  br i1/  %%sel = select i1 %%more, ptr addrspace(1) %%p, ptr addrspace(1) %%q\n&/' %t.ll >> %t-negative.ll
; RUN: opt -S -verify-each -mtriple=x86_64 -mcpu=haswell -force-vector-width=4 -passes=loop-vectorize %t-negative.ll | FileCheck %s --check-prefix=SCALAR --implicit-check-not=vector.body
; SCALAR-LABEL: @narrow(
; SCALAR: load atomic i32, ptr addrspace(3)
; SCALAR-LABEL: @stride(
; SCALAR: getelementptr inbounds i32, ptr addrspace(1) %p, i64 2
; SCALAR-LABEL: @variable(
; SCALAR: getelementptr inbounds i32, ptr addrspace(1) %p, i64 %n
; SCALAR-LABEL: @compare(
; SCALAR: icmp eq ptr addrspace(1)
; SCALAR-LABEL: @cast(
; SCALAR: ptrtoint ptr addrspace(1)
; SCALAR-LABEL: @select(
; SCALAR: select i1 %more, ptr addrspace(1)

target triple = "x86_64-unknown-linux-gnu"

; A use of the increment outside the loop escapes the address recurrence.
; CHECK-LABEL: @escape(
; CHECK: store atomic i32
; CHECK: ret ptr addrspace(1)
define ptr addrspace(1) @escape(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %q, %loop ]
  store atomic i32 7, ptr addrspace(1) %p unordered, align 4
  %q = getelementptr inbounds i32, ptr addrspace(1) %p, i64 1
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret ptr addrspace(1) %q
}

; The same pointer occurs as the stored value and destination.
; CHECK-LABEL: @store_address(
; CHECK: store ptr addrspace(1) %p, ptr addrspace(1) %p
define void @store_address(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %q, %loop ]
  store ptr addrspace(1) %p, ptr addrspace(1) %p, align 8
  %q = getelementptr inbounds i64, ptr addrspace(1) %p, i64 1
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; Even an address-only induction must pass loop dependence analysis.
; CHECK-LABEL: @dependent(
; CHECK: load atomic i32
; CHECK: store atomic i32
define void @dependent(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %q, %loop ]
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %s = add i32 %v, 3
  %q = getelementptr inbounds i32, ptr addrspace(1) %p, i64 1
  store atomic i32 %s, ptr addrspace(1) %q unordered, align 4
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; A pointer retained for deoptimization is not just a memory address.
; CHECK-LABEL: @deopt_use(
; CHECK: load atomic i32
; CHECK: "deopt"(ptr addrspace(1) %q)
declare void @poll()

define void @deopt_use(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %q, %loop ]
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %q = getelementptr inbounds i32, ptr addrspace(1) %p, i64 1
  call void @poll() [ "deopt"(ptr addrspace(1) %q) ]
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; Scalarizing a predicated store can collect the per-lane addresses into
; a vector of heap pointers before later passes simplify them.
; CHECK-LABEL: @conditional(
; CHECK: store atomic i8
define void @conditional(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %cont ]
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %q, %cont ]
  %q = getelementptr inbounds i8, ptr addrspace(1) %p, i64 1
  %v = load atomic i8, ptr addrspace(1) %p unordered, align 1
  %s = add i8 %v, 3
  %cond = icmp eq i8 %v, 7
  br i1 %cond, label %then, label %cont
then:
  store atomic i8 %s, ptr addrspace(1) %p unordered, align 1
  br label %cont
cont:
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}
