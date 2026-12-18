; RUN: opt -S -verify-each -mcpu=haswell -passes='loop-vectorize,slp-vectorizer,vector-combine' %s | FileCheck %s
; RUN: opt -S -verify-each -mcpu=haswell -passes='loop-vectorize,slp-vectorizer,vector-combine' -jeandle-vectorize-unordered=false %s | FileCheck %s
; RUN: opt -S -verify-each -mcpu=haswell -passes=slp-vectorizer -slp-threshold=-100 %s | FileCheck %s --check-prefix=CMP
; RUN: opt -S -verify-each -mcpu=haswell -passes='default<O3>' %s | FileCheck %s --check-prefix=GENERIC

target datalayout = "e-m:e-i64:64-n8:16:32:64-S128-p3:32:32"
target triple = "x86_64-unknown-linux-gnu"

; An integer access in the same loop must not enable widening an oop decode.
; CHECK-LABEL: define hotspotcc i32 @mixed(
; CHECK-NOT: vector.body:
; CHECK: load atomic i32
; CHECK: load atomic ptr addrspace(3)
; CHECK: addrspacecast ptr addrspace(3)
; CHECK: icmp eq ptr addrspace(1)
define hotspotcc i32 @mixed(ptr addrspace(1) %objects, ptr addrspace(1) %ints, i64 %n) {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %add, %loop ]
  %pi = getelementptr i32, ptr addrspace(1) %ints, i64 %i
  %v = load atomic i32, ptr addrspace(1) %pi unordered, align 4
  %po = getelementptr ptr addrspace(3), ptr addrspace(1) %objects, i64 %i
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %po unordered, align 4
  %obj = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %null = icmp eq ptr addrspace(1) %obj, null
  %inc = select i1 %null, i32 %v, i32 0
  %add = add i32 %sum, %inc
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %add
}

; Oop values must stay scalar even if every access is already simple.
; CHECK-LABEL: define void @fill(
; CHECK-NOT: vector.body:
; CHECK: store ptr addrspace(1) %obj
define void @fill(ptr addrspace(1) %a, ptr addrspace(1) %obj, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %p = getelementptr ptr addrspace(1), ptr addrspace(1) %a, i64 %i
  store ptr addrspace(1) %obj, ptr addrspace(1) %p, align 8
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; CHECK-LABEL: define void @copy(
; CHECK-COUNT-4: load atomic ptr addrspace(3)
; CHECK-COUNT-4: store atomic ptr addrspace(3)
define void @copy(ptr noalias %a, ptr noalias %b) "java-method"="1" {
  %a1 = getelementptr ptr addrspace(3), ptr %a, i64 1
  %a2 = getelementptr ptr addrspace(3), ptr %a, i64 2
  %a3 = getelementptr ptr addrspace(3), ptr %a, i64 3
  %b1 = getelementptr ptr addrspace(3), ptr %b, i64 1
  %b2 = getelementptr ptr addrspace(3), ptr %b, i64 2
  %b3 = getelementptr ptr addrspace(3), ptr %b, i64 3
  %v0 = load atomic ptr addrspace(3), ptr %a unordered, align 4
  %v1 = load atomic ptr addrspace(3), ptr %a1 unordered, align 4
  %v2 = load atomic ptr addrspace(3), ptr %a2 unordered, align 4
  %v3 = load atomic ptr addrspace(3), ptr %a3 unordered, align 4
  store atomic ptr addrspace(3) %v0, ptr %b unordered, align 4
  store atomic ptr addrspace(3) %v1, ptr %b1 unordered, align 4
  store atomic ptr addrspace(3) %v2, ptr %b2 unordered, align 4
  store atomic ptr addrspace(3) %v3, ptr %b3 unordered, align 4
  ret void
}

; SLP may combine integer results but must leave the reference operations scalar.
; CMP-LABEL: define void @compare(
; CMP-COUNT-4: addrspacecast ptr addrspace(3)
; CMP-COUNT-4: icmp eq ptr addrspace(1)
; CMP: store <4 x i32>
define void @compare(ptr %p, ptr addrspace(3) %a, ptr addrspace(3) %b, ptr addrspace(3) %c, ptr addrspace(3) %d) gc "hotspotgc" {
  %a0 = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %a1 = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %a2 = addrspacecast ptr addrspace(3) %c to ptr addrspace(1)
  %a3 = addrspacecast ptr addrspace(3) %d to ptr addrspace(1)
  %c0 = icmp eq ptr addrspace(1) %a0, null
  %c1 = icmp eq ptr addrspace(1) %a1, null
  %c2 = icmp eq ptr addrspace(1) %a2, null
  %c3 = icmp eq ptr addrspace(1) %a3, null
  %v0 = zext i1 %c0 to i32
  %v1 = zext i1 %c1 to i32
  %v2 = zext i1 %c2 to i32
  %v3 = zext i1 %c3 to i32
  %p1 = getelementptr i32, ptr %p, i64 1
  %p2 = getelementptr i32, ptr %p, i64 2
  %p3 = getelementptr i32, ptr %p, i64 3
  store i32 %v0, ptr %p
  store i32 %v1, ptr %p1
  store i32 %v2, ptr %p2
  store i32 %v3, ptr %p3
  ret void
}

; Unrelated clients can still vectorize simple pointers in the same address space.
; CHECK-LABEL: define void @generic(
; CHECK: vector.body:
; CHECK: store <{{[0-9]+}} x ptr addrspace(1)>
define void @generic(ptr %a, ptr addrspace(1) %obj, i64 %n) {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %p = getelementptr ptr addrspace(1), ptr %a, i64 %i
  store ptr addrspace(1) %obj, ptr %p, align 8
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; GENERIC-LABEL: define void @ordinary(
; GENERIC-NOT: vector.body:
; GENERIC: store atomic i32
; GENERIC-NOT: store <
; GENERIC: ret void
define void @ordinary(ptr %a, i64 %n) {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %p = getelementptr i32, ptr %a, i64 %i
  store atomic i32 1, ptr %p unordered, align 4
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}
