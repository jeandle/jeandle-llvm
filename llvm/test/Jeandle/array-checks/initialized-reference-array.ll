; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s --check-prefix=FULL
; RUN: sed 's/label %reject, label %write/label %join, label %write/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/store atomic ptr addrspace(3) %value/store atomic ptr addrspace(3) null/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/; publish/call void @publish(ptr addrspace(1) %array)/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/phi i32 \[ 0,/phi i32 [ 1,/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/icmp ult i32 %index, %length/icmp ule i32 %index, %length/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP

; RUN: sed 's/store atomic ptr addrspace(3) %narrow/store atomic ptr addrspace(3) null/' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=KEEP

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare void @publish(ptr addrspace(1))
declare void @use(ptr addrspace(3))

define i1 @lookup(ptr %source, i32 noundef %length, i32 noundef %index, i32 noundef %patch,
                  ptr addrspace(1) noundef nonnull %replacement) {
; FULL-LABEL: define i1 @lookup(
; FULL: %selected = load atomic ptr addrspace(3), {{.*}}!nonnull
; KEEP-LABEL: define i1 @lookup(
; KEEP: %selected = load atomic ptr addrspace(3),
; KEEP-NOT: !nonnull
; KEEP: call void @use(ptr addrspace(3) %selected)
entry:
  %array = call nonnull ptr addrspace(1) @jeandle.new_array(ptr null, i32 %length, i32 0, i32 16, i32 0, i1 false, i1 false)
  %empty = icmp eq i32 %length, 0
  br i1 %empty, label %join, label %preheader
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %write ]
  %offset = zext i32 %i to i64
  %src = getelementptr ptr addrspace(3), ptr %source, i64 %offset
  %value = load atomic ptr addrspace(3), ptr %src unordered, align 4, !noundef !0
  %wide = addrspacecast ptr addrspace(3) %value to ptr addrspace(1)
  %missing = icmp eq ptr addrspace(1) %wide, null
  br i1 %missing, label %reject, label %write
write:
  %base = getelementptr inbounds i8, ptr addrspace(1) %array, i64 16
  %dest = getelementptr inbounds ptr addrspace(3), ptr addrspace(1) %base, i64 %offset
  store atomic ptr addrspace(3) %value, ptr addrspace(1) %dest unordered, align 4, !jeandle.array.access !0
  %next = add nuw i32 %i, 1
  %done = icmp eq i32 %next, %length
  br i1 %done, label %complete, label %loop
complete:
  br label %join
join:
  ; publish
  %can.patch = icmp ult i32 %patch, %length
  br i1 %can.patch, label %write.patch, label %check.read
write.patch:
  %patch.base = getelementptr inbounds i8, ptr addrspace(1) %array, i64 16
  %patchIndex = zext i32 %patch to i64
  %other = getelementptr ptr addrspace(3), ptr addrspace(1) %patch.base, i64 %patchIndex
  %narrow = addrspacecast ptr addrspace(1) %replacement to ptr addrspace(3)
  store atomic ptr addrspace(3) %narrow, ptr addrspace(1) %other unordered, align 4, !jeandle.array.access !0
  br label %check.read
check.read:
  %in.bounds = icmp ult i32 %index, %length
  br i1 %in.bounds, label %read, label %reject
read:
  %read.base = getelementptr inbounds i8, ptr addrspace(1) %array, i64 16
  %idx = zext i32 %index to i64
  %slot = getelementptr inbounds ptr addrspace(3), ptr addrspace(1) %read.base, i64 %idx
  %selected = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4, !noundef !0, !jeandle.array.access !0
  call void @use(ptr addrspace(3) %selected)
  %present = icmp ne ptr addrspace(3) %selected, null
  ret i1 %present
reject:
  ret i1 false
}

!java-method-compilation = !{}
!0 = !{}
