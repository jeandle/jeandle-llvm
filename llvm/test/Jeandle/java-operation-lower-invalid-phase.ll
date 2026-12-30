; RUN: split-file %s %t
; RUN: not --crash opt -passes='java-operation-lower<phase=0>' -S %t/bogus.ll 2>&1 | FileCheck %s --check-prefix=BOGUS
; RUN: not --crash opt -passes='java-operation-lower<phase=0>' -S %t/overflow.ll 2>&1 | FileCheck %s --check-prefix=OVERFLOW

; BOGUS: LLVM ERROR: invalid "lower-phase" attribute value 'bogus' on function '@op'
; OVERFLOW: LLVM ERROR: invalid "lower-phase" attribute value '99999999999999999999' on function '@op'

;--- bogus.ll
define i32 @root(i32 %x) {
  %r = call i32 @op(i32 %x)
  ret i32 %r
}

define i32 @op(i32 %x) "lower-phase"="bogus" {
  ret i32 %x
}

;--- overflow.ll
define i32 @root(i32 %x) {
  %r = call i32 @op(i32 %x)
  ret i32 %r
}

define i32 @op(i32 %x) "lower-phase"="99999999999999999999" {
  ret i32 %x
}
