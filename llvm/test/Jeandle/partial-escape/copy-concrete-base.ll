; RUN: opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/primitive-copy-windows.cblog %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare void @jeandle.copy(ptr addrspace(1), i64, ptr addrspace(1), i64, i64, ptr, ptr, i64, i64)
attributes #0 = { "jeandle.copy.kind"="arraycopy" "jeandle.copy.validated" }
!java-method-compilation = !{}
!0 = !{i64 12346}

; A folded reference field load can name a not-yet-inserted field phi.
; Keep the copy until the actual destination is available for inspection.
; CHECK-LABEL: @field_phi(
; CHECK: %src = call {{.*}}@jeandle.new_array
; CHECK: [[PHI:%.*]] = phi ptr addrspace(1)
; CHECK: [[N:%.*]] = addrspacecast ptr addrspace(1) [[PHI]] to ptr addrspace(3)
; CHECK: [[DEST:%.*]] = addrspacecast ptr addrspace(3) [[N]] to ptr addrspace(1)
; CHECK-NOT: store atomic i32
; CHECK: call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) [[DEST]],
define void @field_phi(i1 %c, ptr addrspace(3) %left, ptr addrspace(3) %right) gc "hotspotgc" {
entry:
  %src = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %holder = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10003 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %slot = getelementptr i8, ptr addrspace(1) %holder, i64 16
  br i1 %c, label %l, label %r
l:
  store ptr addrspace(3) %left, ptr addrspace(1) %slot, align 4
  br label %join
r:
  store ptr addrspace(3) %right, ptr addrspace(1) %slot, align 4
  br label %join
join:
  %load = load ptr addrspace(3), ptr addrspace(1) %slot, align 4, !java-klass !0
  %dest = addrspacecast ptr addrspace(3) %load to ptr addrspace(1)
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dest, i64 0, i64 1, ptr null, ptr null, i64 1, i64 1) #0
  ret void
}

; The alias is hidden behind a compressed reference decode.
; CHECK-LABEL: @derived_alias(
; CHECK: %src = call {{.*}}@jeandle.new_array
; CHECK-NOT: load ptr addrspace(3)
; CHECK-NOT: store atomic i32
; CHECK: call void @jeandle.copy(
define void @derived_alias(ptr addrspace(1) %array) gc "hotspotgc" {
  %src = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %holder = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10003 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %slot = getelementptr i8, ptr addrspace(1) %holder, i64 16
  %part = getelementptr i8, ptr addrspace(1) %array, i64 4
  %compressed = addrspacecast ptr addrspace(1) %part to ptr addrspace(3)
  store ptr addrspace(3) %compressed, ptr addrspace(1) %slot, align 4
  %load = load ptr addrspace(3), ptr addrspace(1) %slot, align 4, !java-klass !0
  %dest = addrspacecast ptr addrspace(3) %load to ptr addrspace(1)
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dest, i64 0, i64 1, ptr null, ptr null, i64 1, i64 1) #0
  ret void
}
