; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/../partial-escape/Inputs/primitive-copy-windows.cblog %s -o %t
; RUN: FileCheck %s --check-prefix=PEA < %t
; RUN: opt -S -verify-each -passes='default<O3>' -mcpu=icelake-server %t | FileCheck %s --check-prefix=SLP
;
; PEA-LABEL: @checked_payload(
; PEA-NOT: @jeandle.new_array
; PEA-NOT: select i1 {{.*}}, ptr
; PEA-NOT: @jeandle.memcmp
; PEA: ret i32
;
; SLP-LABEL: @checked_payload(
; SLP-DAG: load <8 x i64>, ptr %src
; SLP-DAG: load <8 x i64>, ptr addrspace(1) %real
; SLP: icmp ne <8 x i64>
; SLP: ret i32

target datalayout = "e-p:64:64-p1:64:64"
target triple = "x86_64-unknown-linux-gnu"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)
!java-method-compilation = !{}
!0 = !{}
define i32 @checked_payload(ptr addrspace(1) noalias noundef dereferenceable(64) %real, ptr noalias noundef dereferenceable(64) %src) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 64, i32 80, i32 16, i32 100, i1 false, i1 false)
  %q0 = getelementptr i64, ptr %src, i64 0
  %v0 = load i64, ptr %q0, align 1, !noundef !0
  %p0 = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i64 %v0, ptr addrspace(1) %p0, align 1
  %q1 = getelementptr i64, ptr %src, i64 1
  %v1 = load i64, ptr %q1, align 1, !noundef !0
  %p1 = getelementptr i8, ptr addrspace(1) %a, i64 24
  store i64 %v1, ptr addrspace(1) %p1, align 1
  %q2 = getelementptr i64, ptr %src, i64 2
  %v2 = load i64, ptr %q2, align 1, !noundef !0
  %p2 = getelementptr i8, ptr addrspace(1) %a, i64 32
  store i64 %v2, ptr addrspace(1) %p2, align 1
  %q3 = getelementptr i64, ptr %src, i64 3
  %v3 = load i64, ptr %q3, align 1, !noundef !0
  %p3 = getelementptr i8, ptr addrspace(1) %a, i64 40
  store i64 %v3, ptr addrspace(1) %p3, align 1
  %q4 = getelementptr i64, ptr %src, i64 4
  %v4 = load i64, ptr %q4, align 1, !noundef !0
  %p4 = getelementptr i8, ptr addrspace(1) %a, i64 48
  store i64 %v4, ptr addrspace(1) %p4, align 1
  %q5 = getelementptr i64, ptr %src, i64 5
  %v5 = load i64, ptr %q5, align 1, !noundef !0
  %p5 = getelementptr i8, ptr addrspace(1) %a, i64 56
  store i64 %v5, ptr addrspace(1) %p5, align 1
  %q6 = getelementptr i64, ptr %src, i64 6
  %v6 = load i64, ptr %q6, align 1, !noundef !0
  %p6 = getelementptr i8, ptr addrspace(1) %a, i64 64
  store i64 %v6, ptr addrspace(1) %p6, align 1
  %q7 = getelementptr i64, ptr %src, i64 7
  %v7 = load i64, ptr %q7, align 1, !noundef !0
  %p7 = getelementptr i8, ptr addrspace(1) %a, i64 72
  store i64 %v7, ptr addrspace(1) %p7, align 1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p0, ptr addrspace(1) %real, i64 64) "jeandle.memcmp.validated"
  ret i32 %r
}
