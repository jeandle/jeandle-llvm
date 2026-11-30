; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu < %s | FileCheck %s

define void @atomic_merged_store(ptr %p, float %low, i32 %high) {
; CHECK-LABEL: atomic_merged_store:
; CHECK: movq
; CHECK-NOT: movss
  %low_bits = bitcast float %low to i32
  %low64 = zext i32 %low_bits to i64
  %high64 = zext i32 %high to i64
  %shifted = shl i64 %high64, 32
  %merged = or i64 %low64, %shifted
  store atomic i64 %merged, ptr %p release, align 8
  ret void
}
