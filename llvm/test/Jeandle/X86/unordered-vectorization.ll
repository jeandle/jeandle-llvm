; RUN: opt -S -verify-each -mcpu=haswell -passes='print<access-info>,loop-vectorize' %s 2>&1 | FileCheck %s --check-prefixes=LOOP,ORDERED
; RUN: opt -S -verify-each -mcpu=haswell -passes=slp-vectorizer %s | FileCheck %s --check-prefixes=SLP,ORDERED
; RUN: opt -S -verify-each -mcpu=haswell -passes=vector-combine %s | FileCheck %s --check-prefix=WIDEN
; RUN: opt -S -verify-each -mcpu=haswell -jeandle-vectorize-unordered=false -passes='loop-vectorize,slp-vectorizer,vector-combine' %s | FileCheck %s --check-prefixes=OFF,ORDERED
; RUN: sed 's/ gc "hotspotgc"//' %s | opt -S -verify-each -mcpu=haswell -passes='loop-vectorize,slp-vectorizer,vector-combine' | FileCheck %s --check-prefixes=OFF,ORDERED
; RUN: opt -disable-output -passes='jeandle<O3>' -print-pipeline-passes %s | FileCheck %s --check-prefix=PIPE --implicit-check-not=sandbox-vectorizer --implicit-check-not=load-store-vectorizer

; RUN: sed -n '/^define void @update(/,/^}/p' %s > %t.ll
; RUN: sed 's/ atomic / /g;s/ unordered,/,/g' %t.ll | opt -S -verify-each -mtriple=x86_64 -mcpu=haswell -jeandle-vectorize-unordered=false -passes=loop-vectorize | FileCheck %s --check-prefix=PLAIN
; RUN: sed 's/ unordered,/ monotonic,/g' %t.ll | opt -S -verify-each -mtriple=x86_64 -mcpu=haswell -passes=loop-vectorize | FileCheck %s --check-prefix=MONOTONIC
; RUN: sed 's/ atomic / atomic volatile /g' %t.ll | opt -S -verify-each -mtriple=x86_64 -mcpu=haswell -passes=loop-vectorize | FileCheck %s --check-prefix=VOLATILE

target triple = "x86_64-unknown-linux-gnu"

; PIPE: loop-vectorize<
; PIPE-SAME: slp-vectorizer
; PIPE-SAME: vector-combine

; A conservative access-info query must not prevent the vectorizer from
; analyzing the same loop with unordered accesses enabled.
; LOOP: read with atomic ordering or volatile read
; LOOP-LABEL: define void @update(
; LOOP: vector.body:
; LOOP: load <{{[0-9]+}} x i32>, ptr addrspace(1)
; LOOP: add <{{[0-9]+}} x i32>
; LOOP: store <{{[0-9]+}} x i32>
; LOOP: load atomic i32, ptr addrspace(1) {{.*}} unordered
; LOOP: store atomic i32 {{.*}} unordered
; PLAIN: vector.body:
; PLAIN: load <{{[0-9]+}} x i32>
; PLAIN: store <{{[0-9]+}} x i32>
; MONOTONIC-NOT: vector.body
; MONOTONIC: load atomic i32, ptr addrspace(1) {{.*}} monotonic
; MONOTONIC: store atomic i32 {{.*}} monotonic
; VOLATILE-NOT: vector.body
; VOLATILE: load atomic volatile i32, ptr addrspace(1) {{.*}} unordered
; VOLATILE: store atomic volatile i32 {{.*}} unordered
; OFF-LABEL: define void @update(
; OFF-NOT: vector.body
; OFF: load atomic i32, ptr addrspace(1) {{.*}} unordered
; OFF: store atomic i32 {{.*}} unordered
define void @update(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = getelementptr inbounds i32, ptr addrspace(1) %a, i64 %i
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %sum = add i32 %v, 3
  store atomic i32 %sum, ptr addrspace(1) %p unordered, align 4
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; SLP-LABEL: define void @pack(
; SLP: load <4 x i32>
; SLP: add <4 x i32>
; SLP: store <4 x i32>
; OFF-LABEL: define void @pack(
; OFF-COUNT-4: load atomic i32, ptr {{.*}} unordered
; OFF-COUNT-4: store atomic i32 {{.*}} unordered
define void @pack(ptr %a) gc "hotspotgc" {
  %p1 = getelementptr inbounds i32, ptr %a, i64 1
  %p2 = getelementptr inbounds i32, ptr %a, i64 2
  %p3 = getelementptr inbounds i32, ptr %a, i64 3
  %v0 = load atomic i32, ptr %a unordered, align 4
  %v1 = load atomic i32, ptr %p1 unordered, align 4
  %v2 = load atomic i32, ptr %p2 unordered, align 4
  %v3 = load atomic i32, ptr %p3 unordered, align 4
  %s0 = add i32 %v0, 1
  %s1 = add i32 %v1, 2
  %s2 = add i32 %v2, 3
  %s3 = add i32 %v3, 4
  store atomic i32 %s0, ptr %a unordered, align 4
  store atomic i32 %s1, ptr %p1 unordered, align 4
  store atomic i32 %s2, ptr %p2 unordered, align 4
  store atomic i32 %s3, ptr %p3 unordered, align 4
  ret void
}

; ORDERED-LABEL: define void @ordered(
; ORDERED: load atomic i32, ptr %p monotonic
; ORDERED: load atomic volatile i32, ptr %q unordered
; ORDERED: store atomic i32 {{.*}} release
; ORDERED: store atomic volatile i32 {{.*}} unordered
define void @ordered(ptr %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = getelementptr inbounds i32, ptr %a, i64 %i
  %q = getelementptr inbounds i32, ptr %p, i64 1
  %v = load atomic i32, ptr %p monotonic, align 4
  %w = load atomic volatile i32, ptr %q unordered, align 4
  store atomic i32 %w, ptr %p release, align 4
  store atomic volatile i32 %v, ptr %q unordered, align 4
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; WIDEN-LABEL: define <4 x i32> @insert(
; WIDEN: load <4 x i32>, ptr %a
; OFF-LABEL: define <4 x i32> @insert(
; OFF: load atomic i32, ptr %a unordered
define <4 x i32> @insert(ptr dereferenceable(16) %a) gc "hotspotgc" {
  %v = load atomic i32, ptr %a unordered, align 4
  %r = insertelement <4 x i32> poison, i32 %v, i32 0
  ret <4 x i32> %r
}
