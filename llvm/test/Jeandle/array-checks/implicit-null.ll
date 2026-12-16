; RUN: opt -passes='jeandle-check-optimization' -verify-each -S %s -o %t
; RUN: FileCheck %s < %t
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -enable-implicit-null-checks %t -o - | FileCheck %s --check-prefix=ASM
; RUN: sed 's/i64 12/i64 4096/g' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=WIDEN
; RUN: sed 's/i64 12/i64 -8/g' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=WIDEN
; RUN: sed 's/i64 12/i64 4096/g' %s > %t.large
; RUN: echo '!llvm.module.flags = !{!1}' >> %t.large
; RUN: echo '!1 = !{i32 1, !"jeandle.null-check-page-size", i32 65536}' >> %t.large
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %t.large | FileCheck %s
; RUN: sed 's/) #0 /) /g' %s | opt -passes=jeandle-check-optimization -verify-each -S | FileCheck %s --check-prefix=WIDEN
; REQUIRES: x86-registered-target

target triple = "x86_64-unknown-linux-gnu"

declare i32 @jeandle.arraylength(ptr addrspace(1)) nounwind memory(read)
declare i32 @hot_handler() nounwind

define i32 @hot_null(ptr addrspace(1) noundef %x) {
; CHECK-LABEL: define i32 @hot_null(
; CHECK: br i1 {{.*}}, label %{{.*}}, label %{{.*}}, !make.implicit
; CHECK: }
; ASM-LABEL: hot_null:
; ASM: movl {{.*}} # on-fault:

entry:
  %ok = icmp ne ptr addrspace(1) %x, null
  br i1 %ok, label %not_null, label %is_null, !make.implicit !0
not_null:
  %v = load atomic i32, ptr addrspace(1) %x unordered, align 4
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %x)
  %r = add i32 %v, %len
  ret i32 %r
is_null:
  %e = call i32 @hot_handler()
  ret i32 %e
}

; A combined guard would lose both faulting loads. The second deopt needs
; the first load on the operand stack, with a different recovery BCI.
define i32 @fields(ptr addrspace(1) noundef %a, ptr addrspace(1) noundef %b) {
; CHECK-LABEL: define i32 @fields(
; CHECK: br i1 {{.*}}, label %{{.*}}, label %{{.*}}, !make.implicit
; CHECK: %x = load atomic i32
; CHECK: br i1 {{.*}}, label %{{.*}}, label %{{.*}}, !make.implicit
; CHECK: %y = load atomic i32
; CHECK: "deopt"(i32 5, i32 %x)
; ASM-LABEL: fields:
; ASM-COUNT-2: # on-fault:
; ASM: .llvm_faultmaps
; Large offsets and deopts without permission should still allow widening.
; WIDEN-LABEL: define i32 @fields(
; WIDEN: [[BOTH:%.*]] = and i1 %a.ok, %b.ok
; WIDEN-NEXT: br i1 [[BOTH]], label %second, label %a.fail
entry:
  %a.ok = icmp ne ptr addrspace(1) %a, null
  %wa = call i1 @llvm.experimental.widenable.condition()
  %ga = and i1 %a.ok, %wa
  br i1 %ga, label %first, label %a.fail
first:
  %ax = getelementptr i8, ptr addrspace(1) %a, i64 12
  %x = load atomic i32, ptr addrspace(1) %ax unordered, align 4
  %b.ok = icmp ne ptr addrspace(1) %b, null
  %wb = call i1 @llvm.experimental.widenable.condition()
  %gb = and i1 %b.ok, %wb
  br i1 %gb, label %second, label %b.fail
second:
  %bx = getelementptr i8, ptr addrspace(1) %b, i64 12
  %y = load atomic i32, ptr addrspace(1) %bx unordered, align 4
  %sum = add i32 %x, %y
  ret i32 %sum
a.fail:
  %ar = select i1 %a.ok, i32 -139, i32 -10
  %da = call i32 (...) @llvm.experimental.deoptimize.i32(i32 %ar) #0 ["deopt"(i32 1)]
  ret i32 %da
b.fail:
  %br = select i1 %b.ok, i32 -139, i32 -10
  %db = call i32 (...) @llvm.experimental.deoptimize.i32(i32 %br) #0 ["deopt"(i32 5, i32 %x)]
  ret i32 %db
}

; A non-pointer condition cannot carry implicit-null-check eligibility.
define i32 @stale(i32 noundef %x) {
; CHECK-LABEL: define i32 @stale(
; CHECK: br i1 {{.*}}, label %{{.*}}, label %{{.*}}{{$}}
; CHECK: }
  %ok = icmp ne i32 %x, 0
  br i1 %ok, label %yes, label %no, !make.implicit !0
yes:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32() ["deopt"()]
  ret i32 %d
no:
  ret i32 0
}
declare i32 @llvm.experimental.deoptimize.i32(...)
declare i1 @llvm.experimental.widenable.condition()
attributes #0 = { "jeandle-implicit-null-check" }
!0 = !{}
!java-method-compilation = !{}
