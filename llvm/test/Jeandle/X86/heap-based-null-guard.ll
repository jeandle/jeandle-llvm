; RUN: llc -O3 -mtriple=x86_64-linux-gnu -enable-implicit-null-checks < %s | FileCheck %s

; The two forms of a null guard on a compressed reference with a heap base
; register, as the code generator treats them. The access behind the narrow
; form addresses through the heap base register, which cannot become the
; faulting check: the explicit test stays, and no null-safe decode is needed.
; The wide form keeps the null-safe decode, and its access through the
; decoded register is folded into the faulting check. Which form a Java null
; guard takes is decided by jeandle-oop-comparisons; that pass is pinned by
; oop-comparison-decodes.ll.
define hotspotcc i32 @narrow_guard(i32 %n) "use-compressed-oops"
    gc "hotspotgc" {
; CHECK-LABEL: narrow_guard:
; CHECK: testl %e{{[a-z]+}}, %e{{[a-z]+}}
; CHECK-NEXT: je
; CHECK: movl 16(%r12,%rax,8), %eax
; CHECK-NOT: cmov
; CHECK-NOT: on-fault
entry:
  %test = icmp eq i32 %n, 0
  br i1 %test, label %fail, label %read, !make.implicit !0
read:
  %wide = zext i32 %n to i64
  %shifted = shl i64 %wide, 3
  %base = call i64 @llvm.read_register.i64(metadata !1)
  %addr = add i64 %shifted, %base
  %p = inttoptr i64 %addr to ptr
  %field = getelementptr i8, ptr %p, i64 16
  %v = load i32, ptr %field
  ret i32 %v
fail:
  ret i32 0
}

define hotspotcc i32 @wide_guard(i32 %n) "use-compressed-oops" gc "hotspotgc" {
; CHECK-LABEL: wide_guard:
; CHECK: cmovneq
; CHECK: movl 16(%rax), %eax{{ *}}# on-fault:
entry:
  %wide = zext i32 %n to i64
  %shifted = shl i64 %wide, 3
  %base = call i64 @llvm.read_register.i64(metadata !1)
  %decoded = add i64 %shifted, %base
  %isnull = icmp eq i32 %n, 0
  %safe = select i1 %isnull, i64 0, i64 %decoded
  %p = inttoptr i64 %safe to ptr
  %field = getelementptr i8, ptr %p, i64 16
  %w = icmp eq i64 %safe, 0
  br i1 %w, label %fail, label %read, !make.implicit !0
read:
  %v = load i32, ptr %field
  ret i32 %v
fail:
  ret i32 0
}

declare i64 @llvm.read_register.i64(metadata)
!0 = !{}
!1 = !{!"r12"}
