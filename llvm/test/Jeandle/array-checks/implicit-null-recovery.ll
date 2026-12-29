; RUN: opt -passes='jeandle-null-check-elimination' -verify-each -S %s | FileCheck %s

; CFG simplification copies a null test into the null path of an inlined
; checkcast without its metadata, and O3 can keep only that copy. The
; deoptimization of the copy still states that the check may trap, so the
; metadata is derived from it again after O3.

declare i32 @llvm.experimental.deoptimize.i32(...)
declare i32 @hot_handler()

define i32 @copied(ptr addrspace(1) %o) "java-method" {
; CHECK-LABEL: define i32 @copied(
; CHECK: br i1 %is.null, label %fail, label %pass, !make.implicit
; CHECK: load atomic i32, ptr addrspace(1) %o
entry:
  %is.null = icmp eq ptr addrspace(1) %o, null
  br i1 %is.null, label %fail, label %pass
pass:
  %v = load atomic i32, ptr addrspace(1) %o unordered, align 4
  ret i32 %v
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) #0 [ "deopt"(i32 0) ]
  ret i32 %r
}

; The predicate does not matter: the deoptimization sits on the null edge.
define i32 @copied_ne(ptr addrspace(1) %o) "java-method" {
; CHECK-LABEL: define i32 @copied_ne(
; CHECK: br i1 %not.null, label %pass, label %fail, !make.implicit
entry:
  %not.null = icmp ne ptr addrspace(1) %o, null
  br i1 %not.null, label %pass, label %fail
pass:
  %v = load atomic i32, ptr addrspace(1) %o unordered, align 4
  ret i32 %v
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) #0 [ "deopt"(i32 0) ]
  ret i32 %r
}

; A failure that calls Java code keeps an explicit branch.
define i32 @hot(ptr addrspace(1) %o) "java-method" {
; CHECK-LABEL: define i32 @hot(
; CHECK: br i1 %is.null, label %fail, label %pass{{$}}
entry:
  %is.null = icmp eq ptr addrspace(1) %o, null
  br i1 %is.null, label %fail, label %pass
pass:
  %v = load atomic i32, ptr addrspace(1) %o unordered, align 4
  ret i32 %v
fail:
  %r = call i32 @hot_handler()
  ret i32 %r
}

; The deoptimization of the non-null successor grants nothing.
define i32 @inverted(ptr addrspace(1) %o) "java-method" {
; CHECK-LABEL: define i32 @inverted(
; CHECK: br i1 %not.null, label %fail, label %use{{$}}
entry:
  %not.null = icmp ne ptr addrspace(1) %o, null
  br i1 %not.null, label %fail, label %use
use:
  ret i32 0
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) #0 [ "deopt"(i32 0) ]
  ret i32 %r
}

; A deoptimization without the permission grants nothing.
define i32 @unpermitted(ptr addrspace(1) %o) "java-method" {
; CHECK-LABEL: define i32 @unpermitted(
; CHECK: br i1 %is.null, label %fail, label %pass{{$}}
entry:
  %is.null = icmp eq ptr addrspace(1) %o, null
  br i1 %is.null, label %fail, label %pass
pass:
  %v = load atomic i32, ptr addrspace(1) %o unordered, align 4
  ret i32 %v
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) [ "deopt"(i32 0) ]
  ret i32 %r
}

attributes #0 = { "jeandle-implicit-null-check" }
!java-method-compilation = !{}
