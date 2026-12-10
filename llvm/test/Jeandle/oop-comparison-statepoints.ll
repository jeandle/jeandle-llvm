; RUN: opt -passes='jeandle-oop-comparisons,expand-narrow-oop-cast,rewrite-statepoints-for-gc,function(jeandle-narrow-oop-marker)' -verify-each -S %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare void @poll()
declare hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3)) nounwind "gc-leaf-function" "lower-phase"="9"

; The decode moves to the non-null successor. Its narrow input, originally
; read before the safepoint, is the only root in the outgoing reference.
define ptr addrspace(1) @before(ptr addrspace(3) noundef %n) #0 gc "hotspotgc" {
; CHECK-LABEL: @before(
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "gc-live"(ptr addrspace(3) %n)
; CHECK-SAME: i64 458768, ptr addrspace(3) %n
; CHECK: [[N:%.*]] = call coldcc ptr addrspace(3) @llvm.experimental.gc.relocate
; CHECK: %zero = icmp eq ptr addrspace(3) [[N]], null
; CHECK: live:
; CHECK: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) [[N]])
; CHECK-NEXT: ret ptr addrspace(1) [[W]]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  call void @poll()
  %zero = icmp eq ptr addrspace(1) %w, null
  br i1 %zero, label %exit, label %live
live:
  ret ptr addrspace(1) %w
exit:
  ret ptr addrspace(1) null
}

; The retained Java frame-state slot and return value both use the wide oop.
define ptr addrspace(1) @after(ptr addrspace(3) noundef %n) #0 gc "hotspotgc" {
; CHECK-LABEL: @after(
; CHECK: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n)
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) [[W]])
; CHECK-SAME: "gc-live"(ptr addrspace(1) [[W]])
; CHECK: [[R:%.*]] = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate
; CHECK: ret ptr addrspace(1) [[R]]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  call void @poll() [ "deopt"(i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %w) ]
  ret ptr addrspace(1) %w
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
!java-method-compilation = !{}

; Keep the first narrow reference across the poll for an ordinary identity
; comparison. The Java slot shares that narrow root with the comparison.
declare void @observe(ptr addrspace(1))
define i1 @two_reads(ptr addrspace(1) %slot) #0 gc "hotspotgc" {
; CHECK-LABEL: @two_reads(
; CHECK: [[N:%.*]] = load atomic ptr addrspace(3)
; CHECK: [[W:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) [[N]])
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: ptr addrspace(1) [[W]]
; CHECK-SAME: "deopt"(i64 0, i32 1, i32 1, i64 16, ptr addrspace(3) [[N]], i64 458768, ptr addrspace(3) [[N]])
; CHECK: [[R:%.*]] = call coldcc ptr addrspace(3) @llvm.experimental.gc.relocate
; CHECK: [[M:%.*]] = load atomic ptr addrspace(3)
; CHECK-NEXT: %same = icmp eq ptr addrspace(3) [[R]], [[M]]
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot acquire, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  call void @observe(ptr addrspace(1) %w) [ "deopt"(i64 0, i32 1, i32 1, i64 12, ptr addrspace(1) %w) ]
  %m = load atomic ptr addrspace(3), ptr addrspace(1) %slot seq_cst, align 4
  %other = addrspacecast ptr addrspace(3) %m to ptr addrspace(1)
  %same = icmp eq ptr addrspace(1) %w, %other
  ret i1 %same
}

; Locals in the root and expression stack slots in the inlinee may name the
; same two values. Argument passing still uses decoded pointers.
declare void @keep(ptr addrspace(1), ptr addrspace(1))
define i1 @two_frames(ptr addrspace(3) noundef %a, ptr addrspace(3) noundef %b) #0 gc "hotspotgc" {
; CHECK-LABEL: @two_frames(
; CHECK: [[A:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %a)
; CHECK: [[B:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %b)
; CHECK: @llvm.experimental.gc.statepoint
; CHECK-SAME: @keep, i32 2, i32 0, ptr addrspace(1) [[A]], ptr addrspace(1) [[B]]
; CHECK-SAME: "deopt"(i64 0, i32 3, i32 3, i64 16, ptr addrspace(3) %a, i64 4294967312, ptr addrspace(3) %b, i64 393233, i64 42, i64 0, i32 9, i32 9, i64 65552, ptr addrspace(3) %a, i64 4295032848, ptr addrspace(3) %b,
; CHECK: icmp eq ptr addrspace(3)
  %x = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %y = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  call void @keep(ptr addrspace(1) %x, ptr addrspace(1) %y) [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %x, i64 4294967308, ptr addrspace(1) %y, i64 393233, i64 42, i64 0, i32 9, i32 9, i64 65548, ptr addrspace(1) %x, i64 4295032844, ptr addrspace(1) %y) ]
  %same = icmp eq ptr addrspace(1) %x, %y
  ret i1 %same
}
