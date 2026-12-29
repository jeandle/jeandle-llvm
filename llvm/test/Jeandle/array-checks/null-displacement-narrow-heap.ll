; RUN: opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S %s | FileCheck %s --check-prefix=PLAIN
; RUN: sed -e 's/^  %isnull = icmp eq ptr addrspace(1) %w, null$/  %isnull = icmp eq ptr addrspace(3) %n, null/' -e 's/^  %d = call i32 \(.*\)"deopt"(i64 0, i32 4, i32 4) ]$/  %d = call i32 \1"deopt"(i64 0, i32 4, i32 4, i64 12, ptr addrspace(1) %w) ]/' %s | opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S | FileCheck %s --check-prefix=PINNED

; A heap-based decode adds the heap base to the shifted narrow oop and maps a
; zero narrow oop to null. A displacement below the decoded reference faults
; below the heap base, outside the protected page, so the explicit null
; branch stays. It stays there as well when the tested value is the narrow
; reference and the deopt state of the failing edge names the decoded
; reference, which keeps the select of the decode alive: for a null narrow
; oop both of its arms address zero.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare i64 @llvm.read_register.i64(metadata)
declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))

define hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %narrow) nounwind "gc-leaf-function" "lower-phase"="9" {
entry:
  %p = ptrtoint ptr addrspace(3) %narrow to i32
  %q = zext i32 %p to i64
  %s = shl i64 %q, 3
  %base = call i64 @llvm.read_register.i64(metadata !4)
  %d = add i64 %s, %base
  %isnull = icmp eq ptr addrspace(3) %narrow, null
  %w = select i1 %isnull, i64 0, i64 %d
  %r = inttoptr i64 %w to ptr addrspace(1)
  ret ptr addrspace(1) %r
}

define hotspotcc i32 @read(ptr addrspace(1) %slot) #0 gc "hotspotgc" {
; PLAIN-LABEL: @read(
; PLAIN: br i1 %isnull, label %fail, label %read, !prof !{{[0-9]+}}{{$}}
; PLAIN-NOT: !make.implicit
; PLAIN: getelementptr i8, ptr addrspace(1) %{{[0-9]+}}, i64 -8
; PLAIN: load atomic i32
; PINNED-LABEL: @read(
; PINNED: select i1 %{{[-a-zA-Z$._0-9]+}}, {{(ptr addrspace\(1\) null|i64 0)}}, {{(ptr addrspace\(1\)|i64)}} %{{[-a-zA-Z$._0-9]+}}
; PINNED: br i1 %isnull, label %fail, label %read, !prof !{{[0-9]+}}{{$}}
; PINNED-NOT: !make.implicit
; PINNED: getelementptr i8, ptr addrspace(1) %{{[-a-zA-Z$._0-9]+}}, i64 -8
; PINNED: load atomic i32
entry:
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %isnull = icmp eq ptr addrspace(1) %w, null
  br i1 %isnull, label %fail, label %read, !make.implicit !2, !prof !3
read:
  %g = getelementptr i8, ptr addrspace(1) %w, i64 -8
  %v = load atomic i32, ptr addrspace(1) %g unordered, align 4
  ret i32 %v
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) #1 [ "deopt"(i64 0, i32 4, i32 4) ]
  ret i32 %d
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
attributes #1 = { "jeandle-implicit-null-check" }
!java-method-compilation = !{!1}
!1 = !{i1 true, i1 false}
!2 = !{}
!3 = !{!"branch_weights", i32 1048575, i32 1}
!4 = !{!"heap-base"}
!heap-base = !{!4}
