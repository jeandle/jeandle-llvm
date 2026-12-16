; RUN: opt -passes=jeandle-affine-check-versioning -verify-each -S %s | FileCheck %s

; The canonical spelling of n - 1 - i after InstCombine.
define i1 @reverse(i32 noundef %i, i32 noundef range(i32 0, -2147483648) %n) {
; CHECK-LABEL: @reverse(
; CHECK: body:
; CHECK: ret i1 true
  %in = icmp ult i32 %i, %n
  br i1 %in, label %body, label %exit
body:
  %offset = xor i32 %i, -1
  %index = add nsw i32 %n, %offset
  %ok = icmp ult i32 %index, %n
  ret i1 %ok
exit:
  ret i1 false
}

define i1 @reverse_inclusive(i32 noundef %i, i32 noundef %n) {
; CHECK-LABEL: @reverse_inclusive(
; CHECK: ret i1 %ok
  %in = icmp ule i32 %i, %n
  br i1 %in, label %body, label %exit
body:
  %offset = xor i32 %i, -1
  %index = add i32 %n, %offset
  %ok = icmp ult i32 %index, %n
  ret i1 %ok
exit:
  ret i1 false
}

define i1 @multiply_high(i32 noundef %bits, i32 noundef range(i32 0, -2147483648) %n) {
; CHECK-LABEL: @multiply_high(
; CHECK: body:
; CHECK: ret i1 true
  %empty = icmp eq i32 %n, 0
  br i1 %empty, label %exit, label %body
body:
  %u = and i32 %bits, 2147483647
  %x = zext nneg i32 %u to i64
  %y = zext nneg i32 %n to i64
  %prod = mul nuw nsw i64 %x, %y
  %high = lshr i64 %prod, 31
  %index = trunc nuw nsw i64 %high to i32
  %ok = icmp samesign ugt i32 %n, %index
  ret i1 %ok
exit:
  ret i1 false
}

define i1 @multiply_unmasked(i32 noundef %bits, i32 noundef range(i32 1, -2147483648) %n) {
; CHECK-LABEL: @multiply_unmasked(
; CHECK: ret i1 %ok
  %x = zext i32 %bits to i64
  %y = zext i32 %n to i64
  %prod = mul i64 %x, %y
  %high = lshr i64 %prod, 31
  %index = trunc i64 %high to i32
  %ok = icmp ult i32 %index, %n
  ret i1 %ok
}

define i1 @multiply_empty(i32 noundef %bits, i32 noundef %n) {
; CHECK-LABEL: @multiply_empty(
; CHECK: ret i1 %ok
  %u = and i32 %bits, 2147483647
  %x = zext i32 %u to i64
  %y = zext i32 %n to i64
  %prod = mul i64 %x, %y
  %high = lshr i64 %prod, 31
  %index = trunc i64 %high to i32
  %ok = icmp ult i32 %index, %n
  ret i1 %ok
}

; A flagged conversion must still be defined for the input range.
define i1 @multiply_poison_trunc(i64 noundef range(i64 1, 4294967296) %n, i64 noundef %bits) {
; CHECK-LABEL: @multiply_poison_trunc(
; CHECK: ret i1 %ok
  %u = and i64 %bits, 2147483647
  %prod = mul i64 %n, %u
  %high = lshr i64 %prod, 31
  %index = trunc nsw i64 %high to i32
  %wide = zext i32 %index to i64
  %ok = icmp ult i64 %wide, %n
  ret i1 %ok
}

!java-method-compilation = !{!0}
!0 = !{}
