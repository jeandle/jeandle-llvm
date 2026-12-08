; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s | FileCheck %s

declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) nonnull noundef) nounwind willreturn memory(read)
declare i32 @llvm.experimental.deoptimize.i32(...)
declare i1 @llvm.experimental.widenable.condition()
declare void @jeandle.safepoint_poll()

; A per-iteration widenable check keeps the latch conditional until lowering.
; The safe prefix ends at the shorter length. Its first failing iteration
; must still carry the source value to the original deoptimization point.
define i32 @copy(ptr addrspace(1) noundef nonnull %src, ptr addrspace(1) noundef nonnull %dst) {
; CHECK-LABEL: define i32 @copy(
; CHECK: [[MAIN:%.*]] = call i32 @llvm.umin.i32(i32 %length, i32 %n)
; CHECK: read:
; CHECK: load atomic i32
; CHECK-NOT: br i1
; CHECK: store atomic i32
; CHECK-NOT: br i1
; CHECK: [[MORE:%.*]] = icmp {{.*}}i32 {{.*}}, [[MAIN]]
; CHECK-NEXT: br i1 [[MORE]], label %read, label %main.exit.selector
; CHECK: fail:
; CHECK: [[I:%.*]] = phi i32 [ [[POSTIV:%.*]], %read.postloop ]
; CHECK: [[X:%.*]] = phi i32 [ [[POSTX:%.*]], %read.postloop ]
; CHECK: call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) [ "deopt"(i32 [[I]], i32 [[X]]) ]
; CHECK: read.postloop:
; CHECK: [[POSTX]] = load atomic i32
; CHECK: [[OK:%.*]] = icmp {{.*}}ult i32 [[POSTIV]], %length
; CHECK-NEXT: br i1 [[OK]], label %latch.postloop, label %fail
; CHECK: store atomic i32 [[POSTX]]
entry:
  %n = call i32 @jeandle.arraylength(ptr addrspace(1) %src)
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %dst)
  br label %header
header:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  %more = icmp ult i32 %i, %n
  br i1 %more, label %read, label %done, !prof !0
read:
  %p = getelementptr i32, ptr addrspace(1) %src, i32 %i
  %x = load atomic i32, ptr addrspace(1) %p unordered, align 4
  %ok = icmp ult i32 %i, %length, !jeandle.range.check !1
  %range.wc = call i1 @llvm.experimental.widenable.condition()
  %valid = and i1 %ok, %range.wc
  br i1 %valid, label %latch, label %fail, !prof !0, !jeandle.range.check !1
latch:
  %q = getelementptr i32, ptr addrspace(1) %dst, i32 %i
  store atomic i32 %x, ptr addrspace(1) %q unordered, align 4
  %next = add nuw i32 %i, 1
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %wc = call i1 @llvm.experimental.widenable.condition()
  br i1 %wc, label %header, label %invalid, !prof !0
invalid:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) [ "deopt"(i32 %next) ]
  ret i32 %r
fail:
  %reason = select i1 %ok, i32 -139, i32 -26
  %f = call i32 (...) @llvm.experimental.deoptimize.i32(i32 %reason) [ "deopt"(i32 %i, i32 %x) ]
  ret i32 %f
done:
  ret i32 0
}
!0 = !{!"branch_weights", i32 1048575, i32 1}
!1 = !{i32 22}
!java-method-compilation = !{}
