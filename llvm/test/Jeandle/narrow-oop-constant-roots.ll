; RUN: opt -passes=expand-narrow-oop-cast -verify-each -S %s | FileCheck %s
; RUN: sed 's/"use-compressed-oops"//g' %s | opt -passes=expand-narrow-oop-cast -verify-each -S | FileCheck %s --check-prefix=UNCHANGED
; RUN: sed '/^!java-method-compilation/d' %s | opt -passes=expand-narrow-oop-cast -verify-each -S | FileCheck %s --check-prefix=UNCHANGED
; UNCHANGED: @head = global {{.*}}addrspacecast (ptr addrspace(1) null to ptr addrspace(3))
; UNCHANGED: %n = addrspacecast ptr addrspace(1) null to ptr addrspace(3)

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
@head = global {ptr, [1 x ptr addrspace(3)]} {ptr @tail, [1 x ptr addrspace(3)] [ptr addrspace(3) addrspacecast (ptr addrspace(1) null to ptr addrspace(3))]}
@tail = global ptr @head
; CHECK: @head = global { ptr, [1 x ptr addrspace(3)] } { ptr @tail, [1 x ptr addrspace(3)] zeroinitializer }
; CHECK: @tail = global ptr @head

@nested_gep = global [1 x ptr addrspace(3)] [ptr addrspace(3) getelementptr (i8, ptr addrspace(3) addrspacecast (ptr addrspace(1) null to ptr addrspace(3)), i32 4)]
; CHECK: @nested_gep = global [1 x ptr addrspace(3)] [ptr addrspace(3) getelementptr (i8, ptr addrspace(3) null, i32 4)]
@functions = global [2 x ptr] [ptr dso_local_equivalent @observe, ptr no_cfi @observe]
; CHECK: @functions = global [2 x ptr] [ptr dso_local_equivalent @observe, ptr no_cfi @observe]

declare void @observe()
define ptr addrspace(1) @method(i1 %c, ptr %raw) "java-method"="0" "use-compressed-oops"
    prefix i32 ptrtoint (ptr addrspace(3) addrspacecast (ptr addrspace(1) null to ptr addrspace(3)) to i32) {
; CHECK-LABEL: define ptr addrspace(1) @method
; CHECK-SAME: prefix i32 0
  %other = addrspacecast ptr %raw to ptr addrspace(2)
; CHECK: %other = addrspacecast ptr %raw to ptr addrspace(2)
  %n = addrspacecast ptr addrspace(1) null to ptr addrspace(3)
  call void @observe() [ "deopt"(ptr addrspace(3) %n, ptr addrspace(2) %other) ]
; CHECK: call void @observe() [ "deopt"(ptr addrspace(3) null, ptr addrspace(2) %other) ]
  br i1 %c, label %join, label %fallthrough
fallthrough:
  br label %join
join:
  %p = phi ptr addrspace(1) [addrspacecast (ptr addrspace(3) null to ptr addrspace(1)), %fallthrough], [null, %0]
; CHECK: phi ptr addrspace(1) [ null, %fallthrough ], [ null, %0 ]
  ret ptr addrspace(1) %p
}
!java-method-compilation = !{}
