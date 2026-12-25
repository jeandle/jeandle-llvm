; RUN: opt -S -verify-each -passes=bit-shuffle-folding %s -o %t
; RUN: FileCheck %s --check-prefix=FOLD < %t
; RUN: opt -S -verify-each -passes='bit-shuffle-folding,bit-shuffle-folding' %s | diff %t -
; RUN: opt -S -verify-each -passes='bit-shuffle-folding,instcombine' %s | FileCheck %s --check-prefix=CANON
; RUN: opt -S -verify-each -passes='bit-shuffle-folding,bit-shuffle-folding,instcombine' %s | FileCheck %s --check-prefix=CANON

!java-method-compilation = !{}

declare i32 @llvm.x86.bmi.pext.32(i32, i32)
declare i32 @llvm.x86.bmi.pdep.32(i32, i32)
declare i64 @llvm.x86.bmi.pdep.64(i64, i64)

; 0x01010101 deposits the low four input bits, not the input bits under
; the deposit mask. For example, x = 16 must still test equal to zero.
define i1 @sparse32(i32 %x) {
; FOLD-LABEL: @sparse32(
; FOLD-NEXT: %[[A:.*]] = and i32 %x, 15
; FOLD-NEXT: %[[R:.*]] = icmp eq i32 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
  %c = call i32 @llvm.x86.bmi.pdep.32(i32 %x, i32 16843009)
  %r = icmp eq i32 0, %c
  ret i1 %r
}

define i1 @sparse64(i64 %x) {
; FOLD-LABEL: @sparse64(
; FOLD-NEXT: %[[A:.*]] = and i64 %x, 255
; FOLD-NEXT: %[[R:.*]] = icmp ne i64 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
  %c = call i64 @llvm.x86.bmi.pdep.64(i64 %x, i64 72340172838076673)
  %r = icmp ne i64 %c, 0
  ret i1 %r
}

define i1 @zero_mask(i32 %x) {
; CANON-LABEL: @zero_mask(
; CANON-NEXT: ret i1 true
  %c = call i32 @llvm.x86.bmi.pdep.32(i32 %x, i32 0)
  %r = icmp eq i32 %c, 0
  ret i1 %r
}

define i1 @full_mask(i64 %x) {
; CANON-LABEL: @full_mask(
; CANON-NEXT: %[[R:.*]] = icmp ne i64 %x, 0
; CANON-NEXT: ret i1 %[[R]]
  %c = call i64 @llvm.x86.bmi.pdep.64(i64 %x, i64 -1)
  %r = icmp ne i64 0, %c
  ret i1 %r
}

define i1 @single_bit(i64 %x) {
; FOLD-LABEL: @single_bit(
; FOLD-NEXT: %[[A:.*]] = and i64 %x, 1
; FOLD-NEXT: %[[R:.*]] = icmp eq i64 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
  %c = call i64 @llvm.x86.bmi.pdep.64(i64 %x, i64 -9223372036854775808)
  %r = icmp eq i64 %c, 0
  ret i1 %r
}

define i1 @discarded_bit() {
; FOLD-LABEL: @discarded_bit(
; FOLD-NEXT: ret i1 true
  %c = call i32 @llvm.x86.bmi.pdep.32(i32 16, i32 16843009)
  %r = icmp eq i32 %c, 0
  ret i1 %r
}

define i1 @shared(i64 %x, ptr %out) {
; FOLD-LABEL: @shared(
; FOLD-NEXT: %c = call i64 @llvm.x86.bmi.pdep.64
; FOLD-NEXT: store i64 %c, ptr %out
; FOLD-NEXT: %r = icmp eq i64 %c, 0
  %c = call i64 @llvm.x86.bmi.pdep.64(i64 %x, i64 72340172838076673)
  store i64 %c, ptr %out
  %r = icmp eq i64 %c, 0
  ret i1 %r
}

define i1 @bundled(i32 %x) {
; FOLD-LABEL: @bundled(
; FOLD-NEXT: %c = call i32 @llvm.x86.bmi.pdep.32(i32 %x, i32 16843009) [ "deopt"(i32 %x) ]
; FOLD-NEXT: %r = icmp ne i32 %c, 0
  %c = call i32 @llvm.x86.bmi.pdep.32(i32 %x, i32 16843009) [ "deopt"(i32 %x) ]
  %r = icmp ne i32 %c, 0
  ret i1 %r
}

; The inner shuffle folds to a constant only after the outer shuffle was
; visited. The first pass, not a subsequent invocation, must fold the test.
define i1 @exposed_mask(i32 %x) {
; FOLD-LABEL: @exposed_mask(
; FOLD-NEXT: %[[A:.*]] = and i32 %x, 15
; FOLD-NEXT: %[[R:.*]] = icmp eq i32 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
  %m = call i32 @llvm.x86.bmi.pdep.32(i32 -1, i32 16843009)
  %c = call i32 @llvm.x86.bmi.pdep.32(i32 %x, i32 %m)
  %r = icmp eq i32 %c, 0
  ret i1 %r
}

; The block order makes the worklist see %c while its second user is still
; present. Removing %dead must revisit %c without rescanning the function.
define i1 @exposed_single_use(i32 %x) {
; FOLD-LABEL: @exposed_single_use(
; FOLD-NOT: @llvm.x86.bmi.pdep
; FOLD: %[[A:.*]] = and i32 %x, 15
; FOLD-NEXT: %[[R:.*]] = icmp ne i32 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
entry:
  br label %producer
extra:
  %dead = call i32 @llvm.x86.bmi.pdep.32(i32 -1, i32 %c)
  br label %exit
producer:
  %c = call i32 @llvm.x86.bmi.pdep.32(i32 %x, i32 16843009)
  br label %extra
exit:
  %r = icmp ne i32 %c, 0
  ret i1 %r
}

; Prefer the inverse-pair identity: lowering the zero use of PDEP first
; would otherwise strand the source PEXT in the function.
define i1 @inverse_pair(i32 %x) {
; FOLD-LABEL: @inverse_pair(
; FOLD-NEXT: %[[A:.*]] = and i32 %x, 16843009
; FOLD-NEXT: %[[R:.*]] = icmp ne i32 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
  %i = call i32 @llvm.x86.bmi.pext.32(i32 %x, i32 16843009)
  %o = call i32 @llvm.x86.bmi.pdep.32(i32 %i, i32 16843009)
  %r = icmp ne i32 %o, 0
  ret i1 %r
}

; %dead initially keeps the inner PEXT shared; once it is deleted the
; original inverse-pair rule removes both calls. Do not consume %o early.
define i1 @late_inverse_pair(i32 %x) {
; FOLD-LABEL: @late_inverse_pair(
; FOLD-NEXT: %[[A:.*]] = and i32 %x, 16843009
; FOLD-NEXT: %[[R:.*]] = icmp ne i32 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
  %i = call i32 @llvm.x86.bmi.pext.32(i32 %x, i32 16843009)
  %dead = call i32 @llvm.x86.bmi.pdep.32(i32 -1, i32 %i)
  %o = call i32 @llvm.x86.bmi.pdep.32(i32 %i, i32 16843009)
  %r = icmp ne i32 %o, 0
  ret i1 %r
}

; The comparison did not originally have a zero operand: folding its other
; operand must notify the still-live PDEP even if it was already visited.
define i1 @exposed_zero(i32 %x) {
; FOLD-LABEL: @exposed_zero(
; FOLD-NEXT: %[[A:.*]] = and i32 %x, 15
; FOLD-NEXT: %[[R:.*]] = icmp eq i32 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
  %z = call i32 @llvm.x86.bmi.pdep.32(i32 -1, i32 0)
  %p = call i32 @llvm.x86.bmi.pdep.32(i32 %x, i32 16843009)
  %r = icmp eq i32 %p, %z
  ret i1 %r
}

; Changing the mask of the PEXT does not replace its result, but can make
; its consumer an inverse pair before the deferred zero test is applied.
define i1 @exposed_inner_mask(i32 %x) {
; FOLD-LABEL: @exposed_inner_mask(
; FOLD-NEXT: %[[A:.*]] = and i32 %x, 16843009
; FOLD-NEXT: %[[R:.*]] = icmp eq i32 %[[A]], 0
; FOLD-NEXT: ret i1 %[[R]]
  %m = call i32 @llvm.x86.bmi.pdep.32(i32 -1, i32 16843009)
  %i = call i32 @llvm.x86.bmi.pext.32(i32 %x, i32 %m)
  %o = call i32 @llvm.x86.bmi.pdep.32(i32 %i, i32 16843009)
  %r = icmp eq i32 %o, 0
  ret i1 %r
}
