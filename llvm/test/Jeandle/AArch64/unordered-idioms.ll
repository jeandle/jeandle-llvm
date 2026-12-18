; RUN: opt -S -verify-each -mtriple=aarch64 -mattr=+sve2 -passes=loop-idiom-vectorize %s | FileCheck %s --check-prefixes=MASKED,CHECK,ATOMIC
; RUN: opt -S -verify-each -mtriple=aarch64 -mattr=+sve2 -passes=loop-idiom-vectorize -loop-idiom-vectorize-style=predicated %s | FileCheck %s --check-prefixes=VP,CHECK,ATOMIC
; RUN: opt -S -verify-each -mtriple=aarch64 -mattr=+sve2 -passes=loop-idiom-vectorize -jeandle-vectorize-unordered=false %s | FileCheck %s --check-prefix=OFF --implicit-check-not=vscale
; RUN: sed 's/ gc "hotspotgc"//' %s | opt -S -verify-each -mtriple=aarch64 -mattr=+sve2 -passes=loop-idiom-vectorize | FileCheck %s --check-prefix=OFF --implicit-check-not=vscale
; RUN: sed 's/ gc "hotspotgc"//;s/ atomic / /g;s/ syncscope("singlethread")//g;s/ unordered,/,/g' %s | opt -S -verify-each -mtriple=aarch64 -mattr=+sve2 -passes=loop-idiom-vectorize -loop-idiom-vectorize-style=predicated | FileCheck %s --check-prefixes=VP,CHECK,PLAIN

; CHECK-LABEL: define i32 @compare(
; MASKED: @llvm.masked.load.nxv16i8.p1
; MASKED: @llvm.masked.load.nxv16i8.p0
; VP: @llvm.vp.load.nxv16i8.p1
; VP: @llvm.vp.load.nxv16i8.p0
; CHECK: mismatch_loop:
; PLAIN: load i8, ptr addrspace(1)
; ATOMIC: load atomic i8, ptr addrspace(1) {{.*}} syncscope("singlethread") unordered
; CHECK: load i8, ptr
; CHECK: icmp eq i8
; OFF-LABEL: define i32 @compare(
; OFF: load atomic i8, ptr addrspace(1) {{.*}} syncscope("singlethread") unordered
define i32 @compare(ptr addrspace(1) %a, ptr %b, i32 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %body ]
  %next = add i32 %iv, 1
  %end = icmp eq i32 %next, %n
  br i1 %end, label %exit, label %body
body:
  %i = zext i32 %next to i64
  %pa = getelementptr inbounds i8, ptr addrspace(1) %a, i64 %i
  %x = load atomic i8, ptr addrspace(1) %pa syncscope("singlethread") unordered, align 1
  %pb = getelementptr inbounds i8, ptr %b, i64 %i
  %y = load i8, ptr %pb
  %eq = icmp eq i8 %x, %y
  br i1 %eq, label %loop, label %exit
exit:
  ret i32 %next
}

; CHECK-LABEL: define ptr addrspace(1) @find(
; CHECK: %psearch = phi ptr addrspace(1)
; CHECK: @llvm.masked.load.nxv16i8.p1
; CHECK: %pneedle = phi ptr addrspace(2)
; CHECK: @llvm.masked.load.nxv16i8.p2
; CHECK: %match_start = phi ptr addrspace(1)
; OFF-LABEL: define ptr addrspace(1) @find(
; OFF: load atomic i8, ptr addrspace(1) %p unordered
define ptr addrspace(1) @find(ptr addrspace(1) %a, ptr addrspace(1) %end,
                              ptr addrspace(2) %b, ptr addrspace(2) %limit) gc "hotspotgc" {
entry:
  br label %outer
outer:
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %pn, %advance ]
  %x = load atomic i8, ptr addrspace(1) %p unordered, align 1
  br label %inner
inner:
  %q = phi ptr addrspace(2) [ %b, %outer ], [ %qn, %test ]
  %y = load atomic i8, ptr addrspace(2) %q unordered, align 1
  %eq = icmp eq i8 %x, %y
  br i1 %eq, label %exit, label %test
test:
  %qn = getelementptr inbounds i8, ptr addrspace(2) %q, i64 1
  %done = icmp eq ptr addrspace(2) %qn, %limit
  br i1 %done, label %advance, label %inner
advance:
  %pn = getelementptr inbounds i8, ptr addrspace(1) %p, i64 1
  %finished = icmp eq ptr addrspace(1) %pn, %end
  br i1 %finished, label %exit, label %outer
exit:
  %r = phi ptr addrspace(1) [ %p, %inner ], [ %end, %advance ]
  ret ptr addrspace(1) %r
}
