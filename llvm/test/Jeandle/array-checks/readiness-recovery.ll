; RUN: opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output %s 2>&1 | FileCheck %s --check-prefix=BOTH
; RUN: sed '/^  br i1 %again/s/, !jeandle.range.check !3//' %s | opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output 2>&1 | FileCheck %s --check-prefix=PARTIAL
; RUN: sed '/^  %again = icmp/s/, !jeandle.range.check !3//' %s | opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output 2>&1 | FileCheck %s --check-prefix=PARTIAL
; RUN: sed 's/, !jeandle.range.check !3$//' %s > %t.ll
; RUN: opt -passes=jeandle-check-readiness -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -disable-output %t.ll 2>&1 | FileCheck %s --check-prefix=PARTIAL
; RUN: opt -passes='function(jeandle-check-optimization),default<O3>,function(jeandle-check-readiness)' -jeandle-check-readiness -pass-remarks-analysis=jeandle-check-readiness -verify-each -S %t.ll -o %t.out.ll 2>&1 | FileCheck %s --check-prefix=PARTIAL
; RUN: FileCheck %s --check-prefix=RECOVERY < %t.out.ll
;
; The current store is in bounds, but the latch checks the next index.
; Reconstructing a live value before deopt obscures the direct recovery edge.
; BOTH: range_latch: loop loop: structural=Pass (single-latch-affine), elimination=Fail (in-loop-check)
; PARTIAL: range_latch: loop loop: structural=Pass (single-latch-affine), elimination=Unknown (check-provenance-unknown)

; RECOVERY-LABEL: define void @range_latch(
; RECOVERY: %again = icmp {{.*}}ult i32 %next, %len
; RECOVERY-NEXT: br i1 %again, label %loop, label %fail
; RECOVERY: fail:
; RECOVERY-NEXT: %live = add
; RECOVERY-NEXT: call void (...) @llvm.experimental.deoptimize.isVoid(i32 -26) {{.*}}i32 18, i32 18, {{.*}}i32 %live)

declare void @llvm.experimental.deoptimize.isVoid(...)
define void @range_latch(ptr addrspace(1) noundef nonnull %a) {
entry:
  %lp = getelementptr i8, ptr addrspace(1) %a, i64 12
  %len = load i32, ptr addrspace(1) %lp, !jeandle.array.length !0, !noundef !1, !range !2
  %data = getelementptr i8, ptr addrspace(1) %a, i64 16
  %enter = icmp ult i32 0, %len
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %ix = zext i32 %i to i64
  %p = getelementptr i32, ptr addrspace(1) %data, i64 %ix
  store i32 1, ptr addrspace(1) %p, !jeandle.array.access !3
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, %len, !jeandle.range.check !3
  br i1 %again, label %loop, label %fail, !jeandle.range.check !3
fail:
  %live = add i32 %next, 2
  call void (...) @llvm.experimental.deoptimize.isVoid(i32 -26) ["deopt"(i64 1, i32 18, i32 18, i64 12, ptr addrspace(1) %a, i64 4294967306, i32 %next, i64 8589934602, i32 %live)]
  ret void
exit:
  ret void
}
!0 = !{i32 6}
!1 = !{}
!2 = !{i32 0, i32 -2147483648}
!3 = !{i32 7}
!java-method-compilation = !{}
