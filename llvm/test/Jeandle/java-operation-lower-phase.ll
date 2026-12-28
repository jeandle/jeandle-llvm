; RUN: opt -S -verify-each -passes='java-operation-lower<phase=0>' %s | FileCheck %s --check-prefix=KEEP
; RUN: opt -S -verify-each -passes='java-operation-lower<phase=42>' %s | FileCheck %s --check-prefix=INLINE

; KEEP-LABEL: define i32 @root(
; KEEP-NEXT:    %r = call i32 @op(i32 %x)
; KEEP-NEXT:    ret i32 %r
; INLINE-LABEL: define i32 @root(
; INLINE-NEXT:    ret i32 %x
define i32 @root(i32 %x) {
  %r = call i32 @op(i32 %x)
  ret i32 %r
}

define i32 @op(i32 %x) "lower-phase"="42" {
  ret i32 %x
}
