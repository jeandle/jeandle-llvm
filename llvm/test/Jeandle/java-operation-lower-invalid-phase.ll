; RUN: split-file %s %t
; RUN: not --crash opt -passes='java-operation-lower<phase=0>' -disable-output %t/bogus.ll 2>&1 | FileCheck %s --check-prefix=BOGUS
; RUN: not --crash opt -passes='java-operation-lower<phase=0>' -disable-output %t/overflow.ll 2>&1 | FileCheck %s --check-prefix=OVERFLOW
; RUN: not --crash opt -passes='java-operation-lower<phase=9>' -disable-output %t/underflow.ll 2>&1 | FileCheck %s --check-prefix=UNDERFLOW

; BOGUS: LLVM ERROR: invalid "lower-phase" attribute value 'bogus' on function '@op'
; OVERFLOW: LLVM ERROR: invalid "lower-phase" attribute value '2147483648' on function '@op'
; UNDERFLOW: LLVM ERROR: invalid "lower-phase" attribute value '-2147483649' on function '@jeandle.encode_heap_oop'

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

define i32 @op(i32 %x) "lower-phase"="2147483648" {
  ret i32 %x
}

;--- underflow.ll
; Late oop helpers must also validate the attribute before checking for "9".
define ptr addrspace(3) @root(ptr addrspace(1) %oop) {
  %r = call ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) %oop)
  ret ptr addrspace(3) %r
}

define ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) %oop) "lower-phase"="-2147483649" {
  ret ptr addrspace(3) null
}
