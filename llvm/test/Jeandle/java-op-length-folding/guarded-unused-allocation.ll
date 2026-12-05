; RUN: opt -S --jeandle -verify-each -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog %s | FileCheck %s
; RUN: opt -S --jeandle -jeandle-pea-iterations=0 -verify-each -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog %s | FileCheck %s

; A folded nonnull check must release its failure frame state before length
; folding decides whether the array allocation has any remaining uses.
declare nonnull ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)

@llvm.used = appending global [2 x ptr] [ptr @jeandle.pre_barrier, ptr @jeandle.post_barrier], section "llvm.metadata"

define private hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %addr) #0 {
  ret void
}

define private hotspotcc void @jeandle.post_barrier(ptr addrspace(1) %addr, ptr addrspace(1) captures(none) %oop) #0 {
  ret void
}

; CHECK-LABEL: define {{.*}}i32 @nonnegative(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.arraylength
; CHECK-NOT: @llvm.experimental.deoptimize
; CHECK-NOT: @__llvm_deoptimize
; CHECK: ret i32 %positive
define i32 @nonnegative(i32 noundef %n) {
entry:
  %positive = and i32 %n, 65535
  %a = call noundef nonnull ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 %positive, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %ok = icmp ne ptr addrspace(1) %a, null
  %wc = call i1 @llvm.experimental.widenable.condition()
  %guard = and i1 %ok, %wc
  br i1 %guard, label %pass, label %fail
pass:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  ret i32 %len
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) [ "deopt"(ptr addrspace(1) %a) ]
  ret i32 %r
}

attributes #0 = { noinline "lower-phase"="1" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!0 = !{i32 5}
