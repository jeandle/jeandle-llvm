; RUN: opt -passes='loop-simplify,lcssa,print<assumptions>,safepoint-budget-strip-mining,instsimplify' -jeandle-loop-strip-mining-iter=4 -verify-each -S %s | FileCheck %s --check-prefix=BUDGET
; RUN: opt -passes='loop-simplify,lcssa,safepoint-budget-strip-mining,instsimplify' -jeandle-loop-strip-mining-iter=4 -verify-each -S %s | FileCheck %s --check-prefix=BUDGET
; RUN: opt -passes='loop-simplify,lcssa,print<assumptions>,safepoint-loop-limit-versioning,instsimplify' -jeandle-loop-strip-mining-iter=0 -verify-each -S %s | FileCheck %s --check-prefix=LIMIT
; RUN: opt -passes='loop-simplify,lcssa,print<assumptions>,safepoint-strip-mining<inclusive-loop-versioning>,instsimplify' -jeandle-loop-strip-mining-iter=4 -jeandle-enable-inclusive-loop-versioning -verify-each -S %s | FileCheck %s --check-prefix=LIMIT
;
; InstSimplify must find the assumption for each copy of the load whether
; the cache was scanned before the transformation or first queried afterwards.

declare hotspotcc void @jeandle.safepoint_poll()
declare void @llvm.assume(i1)

; BUDGET-LABEL: @budget(
; BUDGET: call void @llvm.assume(i1 %valid.fast)
; BUDGET-NEXT: store i32 1, ptr %out
; BUDGET: call void @llvm.assume(i1 %valid)
; BUDGET-NEXT: store i32 1, ptr %out
define void @budget(ptr %out, ptr %flag, ptr %in) "java-method" {
entry:
  br label %header
header:
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"()]
  %x = load volatile i32, ptr %in
  %valid = icmp ult i32 %x, 8
  call void @llvm.assume(i1 %valid)
  %test = icmp ult i32 %x, 16
  %masked = zext i1 %test to i32
  store i32 %masked, ptr %out
  %keep = load volatile i1, ptr %flag
  br i1 %keep, label %header, label %exit
exit:
  ret void
}

; LIMIT-LABEL: @inclusive_down(
; LIMIT: call void @llvm.assume(i1 %valid.{{loop_limit|inclusive}}.slow)
; LIMIT-NEXT: store i32 1, ptr %out
; LIMIT: call void @llvm.assume(i1 %valid)
; LIMIT-NEXT: store i32 1, ptr %out
define i32 @inclusive_down(i32 noundef %start, i32 noundef %limit, ptr %in, ptr %out) "java-method" {
entry:
  br label %loop
loop:
  %iv = phi i32 [ %start, %entry ], [ %next, %loop ]
  %next = add i32 %iv, -1
  %x = load volatile i32, ptr %in
  %valid = icmp ult i32 %x, 8
  call void @llvm.assume(i1 %valid)
  %test = icmp ult i32 %x, 16
  %masked = zext i1 %test to i32
  store i32 %masked, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sge i32 %next, %limit
  br i1 %more, label %loop, label %exit
exit:
  %last = phi i32 [ %next, %loop ]
  ret i32 %last
}
!java-method-compilation = !{}
