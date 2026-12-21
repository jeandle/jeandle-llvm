; RUN: opt -passes='jeandle-late-check-optimization,verify<loops>,verify<domtree>' -verify-each -S %s | FileCheck %s
; RUN: sed 's/i32/i64/g;s/align 4/align 8/' %s | opt -passes=jeandle-late-check-optimization -verify-each -S | FileCheck %s
;
; The late pass can run for a checked sibling or an unprofiled batch.
; Preserve the canonical equality exit of the unchecked fast loop.
declare i32 @llvm.experimental.deoptimize.i32(...)

; CHECK-LABEL: @batch(
; CHECK: loop:
; CHECK: load atomic
; CHECK: icmp {{eq|ne}} i{{32|64}}
; CHECK: br i1
define i32 @batch(ptr %a, i32 noundef %n) {
entry:
  %ok = icmp ne ptr %a, null
  br i1 %ok, label %start, label %fail
start:
  %limit = call i32 @llvm.umax.i32(i32 %n, i32 1)
  br label %loop
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 0) ]
  ret i32 %d
loop:
  %i = phi i32 [ 0, %start ], [ %next, %loop ]
  %sum = phi i32 [ 0, %start ], [ %added, %loop ]
  %index = call i32 @llvm.umin.i32(i32 %i, i32 15)
  %p = getelementptr i32, ptr %a, i32 %index
  %v = load atomic i32, ptr %p unordered, align 4, !jeandle.array.access !0
  %added = add i32 %sum, %v
  %next = add nuw i32 %i, 1
  %done = icmp eq i32 %next, %limit
  br i1 %done, label %exit, label %loop
exit:
  ret i32 %added
}

!0 = !{}
!java-method-compilation = !{}
