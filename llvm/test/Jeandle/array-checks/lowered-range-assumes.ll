; RUN: opt -S -passes='function(require<assumptions>),jeandle-drop-lowered-range-assumes,function(require<assumptions>)' -verify-each %s | FileCheck %s
;
; After predication and unrolling the last lane's comparison can live on
; solely for an assume. Do not drop unrelated facts or operand bundles.

declare void @llvm.assume(i1)

define i1 @last_lane(i64 %i, i64 %n, ptr %p) {
; CHECK-LABEL: define i1 @last_lane(
; CHECK-NOT: %last
; CHECK: %unrelated = icmp
; CHECK-NEXT: call void @llvm.assume(i1 %unrelated)
; CHECK: call void @llvm.assume(i1 true) [ "nonnull"(ptr %p) ]
; CHECK: call void @llvm.assume(i1 %shared)
; CHECK-NEXT: ret i1 %shared
  %last = icmp ult i64 %i, %n, !jeandle.range.check !0
  call void @llvm.assume(i1 %last)
  %unrelated = icmp ne i64 %i, 0
  call void @llvm.assume(i1 %unrelated)
  call void @llvm.assume(i1 true) [ "nonnull"(ptr %p) ]
  %shared = icmp slt i64 %i, %n, !jeandle.range.check !0
  call void @llvm.assume(i1 %shared)
  ret i1 %shared
}

!0 = !{}
