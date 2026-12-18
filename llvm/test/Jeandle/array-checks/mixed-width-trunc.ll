; RUN: opt -S -verify-each -passes=jeandle-affine-check-versioning %s | FileCheck %s
; RUN: opt -S -verify-each -passes=jeandle-check-optimization -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog %s | FileCheck %s

; At the cast traversal limit the operands can have different widths.
; With x=1, n=256 the right hand side is zero, while n=258 gives two.
; CHECK-LABEL: @check(
; CHECK: %b = trunc i64 %n to i8
; CHECK: %bw = zext i8 %b to i32
; CHECK: %r = icmp ult i32 %a4, %bw
; CHECK: ret i1 %r
define i1 @check(i64 noundef range(i64 1,128) %x, i64 noundef range(i64 256,512) %n) "java-method" {
  %a0 = trunc i64 %x to i32
  %z1 = zext i32 %a0 to i64
  %a1 = trunc i64 %z1 to i32
  %z2 = zext i32 %a1 to i64
  %a2 = trunc i64 %z2 to i32
  %z3 = zext i32 %a2 to i64
  %a3 = trunc i64 %z3 to i32
  %z4 = zext i32 %a3 to i64
  %a4 = trunc i64 %z4 to i32
  %b = trunc i64 %n to i8
  %bw = zext i8 %b to i32
  %r = icmp ult i32 %a4, %bw
  ret i1 %r
}
!java-method-compilation = !{}
