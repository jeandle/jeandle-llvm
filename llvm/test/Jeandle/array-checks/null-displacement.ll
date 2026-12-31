; RUN: opt -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -verify-each -S %s | FileCheck %s

; The final permission must reflect the actual address through the tested
; object. A negative load or store keeps its explicit null branch.

declare hotspotcc void @jeandle.pre_barrier(ptr addrspace(1))
declare hotspotcc void @jeandle.post_barrier(ptr addrspace(1), ptr addrspace(1))

define hotspotcc i8 @negative(ptr addrspace(1) noundef %obj) {
; CHECK-LABEL: @negative(
; CHECK: icmp {{eq|ne}} ptr addrspace(1) %obj, null
; CHECK: br i1
; CHECK-NOT: !make.implicit
; CHECK: getelementptr {{.*}}i8, ptr addrspace(1) %obj, i64 -8
; CHECK: load atomic i8
  %isnull = icmp eq ptr addrspace(1) %obj, null
  br i1 %isnull, label %fail, label %read, !make.implicit !0
read:
  %addr = getelementptr i8, ptr addrspace(1) %obj, i64 -8
  %v = load atomic i8, ptr addrspace(1) %addr unordered, align 1
  ret i8 %v
fail:
  ret i8 0
}

define hotspotcc void @negative_store(ptr addrspace(1) noundef %obj) {
; CHECK-LABEL: @negative_store(
; CHECK: br i1
; CHECK-NOT: !make.implicit
; CHECK: getelementptr {{.*}}i8, ptr addrspace(1) %obj, i64 -1
; CHECK: store atomic i8
  %ok = icmp ne ptr addrspace(1) %obj, null
  br i1 %ok, label %write, label %exit, !make.implicit !0
write:
  %addr = getelementptr i8, ptr addrspace(1) %obj, i64 -1
  store atomic i8 1, ptr addrspace(1) %addr unordered, align 1
  br label %exit
exit:
  ret void
}

; A negative displacement from another pointer is irrelevant.
define hotspotcc i8 @unrelated(ptr addrspace(1) noundef %obj, ptr addrspace(1) %other) {
; CHECK-LABEL: @unrelated(
; CHECK: br i1 {{.*}}!make.implicit
; CHECK: getelementptr {{.*}}i8, ptr addrspace(1) %obj, i64 16
; CHECK: load atomic i8
; CHECK: getelementptr {{.*}}i8, ptr addrspace(1) %other, i64 -8
; CHECK: load atomic i8
  %ok = icmp ne ptr addrspace(1) %obj, null
  br i1 %ok, label %read, label %fail, !make.implicit !0
read:
  %addr = getelementptr i8, ptr addrspace(1) %obj, i64 16
  %v = load atomic i8, ptr addrspace(1) %addr unordered, align 1
  %addr2 = getelementptr i8, ptr addrspace(1) %other, i64 -8
  %v2 = load atomic i8, ptr addrspace(1) %addr2 unordered, align 1
  %sum = add i8 %v, %v2
  ret i8 %sum
fail:
  ret i8 0
}

; A positive in-page load followed by a negative access through the SAME oop
; keeps the explicit branch: instruction selection may fold the positive load
; into its user, leaving the negative access as the faulting candidate.
define hotspotcc i32 @mixed_same_oop(ptr addrspace(1) noundef %obj) {
; CHECK-LABEL: @mixed_same_oop(
; CHECK: br i1
; CHECK-NOT: !make.implicit
; CHECK: getelementptr {{.*}}i8, ptr addrspace(1) %obj, i64 16
; CHECK: getelementptr {{.*}}i8, ptr addrspace(1) %obj, i64 -8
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

!java-method-compilation = !{}
!0 = !{}

; Small copies can become plain loads and stores during instruction selection.
declare void @llvm.memcpy.p0.p1.i64(ptr, ptr addrspace(1), i64, i1 immarg)
define hotspotcc void @copy(ptr addrspace(1) noundef %obj, ptr %dst) {
; CHECK-LABEL: @copy(
; CHECK: br i1
; CHECK-NOT: !make.implicit
; CHECK: getelementptr {{.*}}i8, ptr addrspace(1) %obj, i64 -8
; CHECK: call void @llvm.memcpy
  %ok = icmp ne ptr addrspace(1) %obj, null
  br i1 %ok, label %read, label %exit, !make.implicit !0
read:
  %src = getelementptr i8, ptr addrspace(1) %obj, i64 -8
  call void @llvm.memcpy.p0.p1.i64(ptr %dst, ptr addrspace(1) %src, i64 5, i1 false)
  br label %exit
exit:
  ret void
}
