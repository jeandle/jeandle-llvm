; REQUIRES: x86-registered-target
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -enable-implicit-null-checks %s -o - | FileCheck %s

; These shapes keep !make.implicit into instruction selection (they do not run
; the IR withdrawal pass). They pin which access the machine pass actually
; converts, explaining why restrictImplicitNullChecks must withdraw a whole
; branch when any access through the tested oop is negative.

; A_add: ISel folds the +16 load into the add, so the machine pass picks the
; -8 access as the faulting op. Converting this would fault below the zero
; page for null (SIGSEGV, not NPE) -- the withdrawal is load-bearing.
; CHECK-LABEL: A_add:
; CHECK: movl -8(%{{[a-z0-9]+}}), %{{[a-z0-9]+}} {{.*}}# on-fault
define hotspotcc i32 @A_add(ptr addrspace(1) %obj) {
entry:
  %ok = icmp ne ptr addrspace(1) %obj, null
  br i1 %ok, label %read, label %fail, !make.implicit !0
read:
  %a1 = getelementptr i8, ptr addrspace(1) %obj, i64 16
  %v1 = load atomic i32, ptr addrspace(1) %a1 unordered, align 4
  %a2 = getelementptr i8, ptr addrspace(1) %obj, i64 -8
  %v2 = load atomic i32, ptr addrspace(1) %a2 unordered, align 4
  %sum = add i32 %v1, %v2
  ret i32 %sum
fail:
  ret i32 0
}

; C_store: the +16 load feeds a store through another base and cannot fold,
; so the machine pass picks the +16 access. This is the C2-parity opportunity
; the IR withdrawal conservatively gives up.
; CHECK-LABEL: C_store:
; CHECK: movl 16(%{{[a-z0-9]+}}), %{{[a-z0-9]+}} {{.*}}# on-fault
define hotspotcc i32 @C_store(ptr addrspace(1) %obj, ptr %out) {
entry:
  %ok = icmp ne ptr addrspace(1) %obj, null
  br i1 %ok, label %read, label %fail, !make.implicit !0
read:
  %a1 = getelementptr i8, ptr addrspace(1) %obj, i64 16
  %v1 = load atomic i32, ptr addrspace(1) %a1 unordered, align 4
  store i32 %v1, ptr %out
  %a2 = getelementptr i8, ptr addrspace(1) %obj, i64 -8
  %v2 = load atomic i32, ptr addrspace(1) %a2 unordered, align 4
  ret i32 %v2
fail:
  ret i32 0
}

!0 = !{}
