; RUN: opt -S -verify-each -mcpu=skylake-avx512 -passes='jeandle<O3>' %s | FileCheck %s --implicit-check-not='x ptr addrspace(1)>'
; RUN: opt -S -verify-each -mcpu=skylake-avx512 -passes='loop-vectorize,slp-vectorizer' -force-vector-width=8 %s | FileCheck %s --check-prefix=VEC --implicit-check-not='x ptr addrspace(1)>'

target triple = "x86_64-pc-linux-gnu"

declare void @poll()

; A vector of derived pointers hoisted past a poll would require per-lane
; relocation. Keep the address calculations scalar even for primitive data.
; CHECK-LABEL: define hotspotcc i32 @scattered(
; CHECK: @llvm.experimental.gc.statepoint
; VEC-LABEL: define hotspotcc i32 @scattered(
; VEC: call void @poll()
define hotspotcc i32 @scattered(ptr addrspace(1) %a, ptr addrspace(1) %b, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %q0 = getelementptr i32, ptr addrspace(1) %a, i32 0
  %v0 = load atomic i32, ptr addrspace(1) %q0 unordered, align 4
  %q1 = getelementptr i32, ptr addrspace(1) %a, i32 16
  %v1 = load atomic i32, ptr addrspace(1) %q1 unordered, align 4
  %q2 = getelementptr i32, ptr addrspace(1) %a, i32 32
  %v2 = load atomic i32, ptr addrspace(1) %q2 unordered, align 4
  %q3 = getelementptr i32, ptr addrspace(1) %a, i32 48
  %v3 = load atomic i32, ptr addrspace(1) %q3 unordered, align 4
  %q4 = getelementptr i32, ptr addrspace(1) %a, i32 64
  %v4 = load atomic i32, ptr addrspace(1) %q4 unordered, align 4
  %q5 = getelementptr i32, ptr addrspace(1) %a, i32 80
  %v5 = load atomic i32, ptr addrspace(1) %q5 unordered, align 4
  %q6 = getelementptr i32, ptr addrspace(1) %a, i32 96
  %v6 = load atomic i32, ptr addrspace(1) %q6 unordered, align 4
  %q7 = getelementptr i32, ptr addrspace(1) %a, i32 112
  %v7 = load atomic i32, ptr addrspace(1) %q7 unordered, align 4
  %s0 = add i32 %v0, 7
  %out0 = getelementptr i32, ptr addrspace(1) %b, i32 0
  store atomic i32 %s0, ptr addrspace(1) %out0 unordered, align 4
  %s1 = add i32 %v1, 7
  %out1 = getelementptr i32, ptr addrspace(1) %b, i32 1
  store atomic i32 %s1, ptr addrspace(1) %out1 unordered, align 4
  %s2 = add i32 %v2, 7
  %out2 = getelementptr i32, ptr addrspace(1) %b, i32 2
  store atomic i32 %s2, ptr addrspace(1) %out2 unordered, align 4
  %s3 = add i32 %v3, 7
  %out3 = getelementptr i32, ptr addrspace(1) %b, i32 3
  store atomic i32 %s3, ptr addrspace(1) %out3 unordered, align 4
  %s4 = add i32 %v4, 7
  %out4 = getelementptr i32, ptr addrspace(1) %b, i32 4
  store atomic i32 %s4, ptr addrspace(1) %out4 unordered, align 4
  %s5 = add i32 %v5, 7
  %out5 = getelementptr i32, ptr addrspace(1) %b, i32 5
  store atomic i32 %s5, ptr addrspace(1) %out5 unordered, align 4
  %s6 = add i32 %v6, 7
  %out6 = getelementptr i32, ptr addrspace(1) %b, i32 6
  store atomic i32 %s6, ptr addrspace(1) %out6 unordered, align 4
  %s7 = add i32 %v7, 7
  %out7 = getelementptr i32, ptr addrspace(1) %b, i32 7
  store atomic i32 %s7, ptr addrspace(1) %out7 unordered, align 4
  call void @poll() [ "deopt"(i32 0) ]
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %s7
}

; VEC-LABEL: define void @stride(
; VEC: ret void
define void @stride(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %index = shl i64 %i, 4
  %p = getelementptr inbounds i32, ptr addrspace(1) %a, i64 %index
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %s = add i32 %v, 1
  store atomic i32 %s, ptr addrspace(1) %p unordered, align 4
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}

; The inner loop must start from the scalar base relocated by the outer poll.
; CHECK-LABEL: define hotspotcc void @batches(
; CHECK: @llvm.experimental.gc.statepoint
; CHECK: [[BASE:%.*]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate
; CHECK: vector.body:
; CHECK: [[ADDR:%.*]] = getelementptr i8, ptr addrspace(1) [[BASE]],
; CHECK: load <{{[0-9]+}} x i32>, ptr addrspace(1) [[ADDR]],
define hotspotcc void @batches(ptr addrspace(1) %a, i64 %n, i64 %batches) gc "hotspotgc" {
entry:
  br label %outer
outer:
  %b = phi i64 [ 0, %entry ], [ %b.next, %done ]
  call void @poll() [ "deopt"(ptr addrspace(1) %a) ]
  br label %loop
loop:
  %i = phi i64 [ 0, %outer ], [ %inc, %loop ]
  %p = phi ptr addrspace(1) [ %a, %outer ], [ %q, %loop ]
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %s = add i32 %v, 3
  store atomic i32 %s, ptr addrspace(1) %p unordered, align 4
  %q = getelementptr inbounds i32, ptr addrspace(1) %p, i64 1
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %done
done:
  %b.next = add nuw i64 %b, 1
  %again = icmp ult i64 %b.next, %batches
  br i1 %again, label %outer, label %exit
exit:
  ret void
}
