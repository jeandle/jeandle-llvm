; RUN: opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S %s | FileCheck %s
; RUN: sed 's/i64 -8$/i64 16/' %s | opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S | FileCheck %s --check-prefix=POSITIVE
; RUN: sed -e '/shl i64 %q, 3/d' -e 's/i64 %decoded to ptr addrspace(1)/i64 %q to ptr addrspace(1)/' %s | opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S | FileCheck %s --check-prefix=UNSCALED
; RUN: sed 's/ptr addrspace(1) %w, i64 -8/ptr addrspace(1) %other, i64 -8/' %s | opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S | FileCheck %s --check-prefix=OTHER
; RUN: sed -e 's/^  %isnull = icmp eq ptr addrspace(1) %w, null$/  %isnull = icmp eq ptr addrspace(3) %n, null/' -e 's/^  %g = getelementptr i8, ptr addrspace(1) %w, i64 -8$/  %g = getelementptr i8, ptr addrspace(1) %w, i64 16/' -e 's/^  %q = zext i32 \(%[-a-zA-Z$._0-9]*\) to i64$/  %biased = add i32 \1, 1073741825\n  %q = zext i32 %biased to i64/' -e 's/^  %decoded = shl i64 %q, 3$/  %decoded = shl i64 %q, 33/' %s | opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S | FileCheck %s --check-prefix=WRAP

; HotSpot raises a NullPointerException from a fault only when the faulting
; address lies in the first page. A zero narrow oop decodes to zero, so an
; access through a null narrow reference faults at its displacement. A
; negative displacement keeps the explicit null branch also when the tested
; value is the narrow reference and the access goes through its decode.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))

define hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %narrow) nounwind "gc-leaf-function" "lower-phase"="9" {
entry:
  %p = ptrtoint ptr addrspace(3) %narrow to i32
  %q = zext i32 %p to i64
  %decoded = shl i64 %q, 3
  %r = inttoptr i64 %decoded to ptr addrspace(1)
  ret ptr addrspace(1) %r
}

define hotspotcc i32 @read(ptr addrspace(1) %slot, ptr addrspace(1) %other) #0 gc "hotspotgc" {
; The fault address of the load would be below address zero.
; CHECK-LABEL: @read(
; CHECK: br i1 %isnull, label %fail, label %read, !prof !{{[0-9]+}}{{$}}
; CHECK-NOT: !make.implicit
; CHECK: getelementptr i8, ptr addrspace(1) %{{[-a-zA-Z$._0-9]+}}, i64 -8
; CHECK: load atomic i32
; A displacement inside the first page keeps the implicit check.
; POSITIVE-LABEL: @read(
; POSITIVE: br i1 %isnull, label %fail, label %read, !prof !{{[0-9]+}}, !make.implicit !{{[0-9]+}}{{$}}
; POSITIVE: getelementptr i8, ptr addrspace(1) %{{[-a-zA-Z$._0-9]+}}, i64 16
; UNSCALED-LABEL: @read(
; UNSCALED: br i1 %isnull, label %fail, label %read, !prof !{{[0-9]+}}{{$}}
; UNSCALED-NOT: !make.implicit
; UNSCALED: getelementptr i8, ptr addrspace(1) %{{[-a-zA-Z$._0-9]+}}, i64 -8
; The displacement of another reference does not matter.
; OTHER-LABEL: @read(
; OTHER: br i1 %isnull, label %fail, label %read, !prof !{{[0-9]+}}, !make.implicit !{{[0-9]+}}{{$}}
; OTHER: getelementptr i8, ptr addrspace(1) %other, i64 -8
; A biased shift that reaches the sign bit addresses memory below zero,
; even at a displacement inside the first page.
; WRAP-LABEL: @read(
; WRAP: br i1 %isnull, label %fail, label %read, !prof !{{[0-9]+}}{{$}}
; WRAP-NOT: !make.implicit
; WRAP: shl {{([a-z]+ )*}}i64 %{{[-a-zA-Z$._0-9]+}}, 33
; WRAP: getelementptr i8, ptr addrspace(1) %{{[-a-zA-Z$._0-9]+}}, i64 16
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
!1 = !{i1 true, i1 true}
!2 = !{}
!3 = !{!"branch_weights", i32 1048575, i32 1}
