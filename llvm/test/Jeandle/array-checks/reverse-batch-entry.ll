; RUN: opt -passes='jeandle<O3>' -jeandle-pea=false -jeandle-loop-strip-mining-iter=0 \
; RUN:   -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -unswitch-threshold=1 -verify-each -S %s | FileCheck %s
; RUN: opt -passes='default<O3>,function(loop(jeandle-unswitch-deopt-exit),simplifycfg)' -unswitch-threshold=1 -verify-each -S %s | FileCheck %s
;
; IndVars expresses the descending range test in terms of the initial index.
; Its failure must use the batch-entry index and accumulator.
; CHECK-LABEL: define i32 @reverse(
; CHECK: entry:
; CHECK: [[BOUND:%[^ ]*]] = icmp ult i32 %start, %length
; CHECK-NEXT: br i1 [[BOUND]], label %{{[^,]+}}, label %fail
; CHECK-NOT: br i1 [[BOUND]]
; CHECK: fail:
; CHECK: @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %start, i32 %initial) ]
declare i32 @llvm.experimental.deoptimize.i32(...)

define i32 @reverse(i32 noundef %start, i32 noundef %length, i32 noundef %initial, ptr %data) {
entry:
  br label %header
header:
  %i = phi i32 [ %start, %entry ], [ %next, %latch ]
  %sum = phi i32 [ %initial, %entry ], [ %add, %latch ]
  %tick = phi i32 [ 0, %entry ], [ %t, %latch ]
  %valid = icmp ult i32 %i, %length
  br i1 %valid, label %body, label %fail
body:
  %addr = getelementptr i32, ptr %data, i32 %i
  %v = load atomic i32, ptr %addr unordered, align 4
  %add = add i32 %sum, %v
  %done = icmp eq i32 %i, 0
  br i1 %done, label %exit, label %latch
latch:
  %next = add nsw i32 %i, -1
  %t = add nuw nsw i32 %tick, 1
  %remain = icmp ult i32 %t, 1000
  br i1 %remain, label %header, label %exit
fail:
  %iv = phi i32 [ %i, %header ]
  %s = phi i32 [ %sum, %header ]
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 %iv, i32 %s) ]
  ret i32 %r
exit:
  ret i32 %add
}
