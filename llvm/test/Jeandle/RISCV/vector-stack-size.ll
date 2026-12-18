; RUN: llc -mtriple=riscv64-linux-gnu -mattr=+v,+zve64d,+zvl256b,-zvl32b -stack-size-section -O3 %s -o - | FileCheck %s --implicit-check-not=vlenb --implicit-check-not=vset

; Jeandle disables Zvl32b after collecting host features. A live vector at a
; call must not introduce an RVV spill area missing from .stack_sizes.
; CHECK-LABEL: carry:
; CHECK: addi sp, sp, -[[SIZE:[0-9]+]]
; CHECK: call callee
; CHECK: addi sp, sp, [[SIZE]]
; CHECK: .section .stack_sizes
; CHECK: .byte [[SIZE]]
define hotspotcc void @carry(ptr addrspace(1) %a) "no-realign-stack" "disable-tail-calls"="true" {
  %x = load <4 x i32>, ptr addrspace(1) %a, align 4
  call void @callee()
  %r = add <4 x i32> %x, <i32 1, i32 2, i32 3, i32 4>
  store <4 x i32> %r, ptr addrspace(1) %a, align 4
  ret void
}

declare void @callee()
