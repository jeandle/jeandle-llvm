; RUN: opt -S --jeandle %s | FileCheck %s --check-prefix=IR
; RUN: opt -S --jeandle %s | llc -O2 -mtriple=x86_64-unknown-linux-gnu -o - | FileCheck %s --check-prefix=ASM

define void @atomic_merged_store(ptr %p, float %low, i32 %high) {
; IR-LABEL: define void @atomic_merged_store(
; IR: store atomic volatile i64 %merged, ptr %p release, align 8
; ASM-LABEL: atomic_merged_store:
; ASM: movq
; ASM-NOT: movss
; ASM-NOT: movl
entry:
  %low_bits = bitcast float %low to i32
  %low64 = zext i32 %low_bits to i64
  %high64 = zext i32 %high to i64
  %shifted = shl i64 %high64, 32
  %merged = or i64 %low64, %shifted
  store atomic i64 %merged, ptr %p release, align 8
  ret void
}

!java-method-compilation = !{}
