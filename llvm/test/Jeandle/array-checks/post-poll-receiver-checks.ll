; RUN: opt -passes=jeandle-late-check-optimization -verify-each -S %s | FileCheck %s
; RUN: opt -passes=jeandle-late-check-optimization -jeandle-late-check-optimization=false -S %s | FileCheck %s --check-prefix=OFF
;
; After bounded polls disappear, an unchanged field identifies the same array
; at loop entry and at every access. An arbitrary callback invalidates that
; identity; keeping its null and bounds failures preserves Java exceptions.
declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(read)
declare i32 @llvm.experimental.deoptimize.i32(...)
define i32 @late_receiver(ptr addrspace(1) noundef nonnull %holder) {
; CHECK-LABEL: define i32 @late_receiver(
; CHECK: loop{{.*}}:
; CHECK-NOT: icmp ult
; CHECK-NOT: icmp eq ptr
; CHECK: %more{{.*}} = icmp
; CHECK-NOT: icmp ult
; CHECK: ret i32
; OFF-LABEL: define i32 @late_receiver(
; OFF: %ok = icmp ult i32
entry:
  %field = getelementptr i8, ptr addrspace(1) %holder, i64 16
  %array = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8, !noundef !0
  %nonnull = icmp ne ptr addrspace(1) %array, null
  br i1 %nonnull, label %length, label %fail
length:
  %n = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %enter = icmp ne i32 %n, 0
  %start = add nsw i32 %n, -1
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ %start, %length ], [ %next, %body ]
  %sum = phi i32 [ 0, %length ], [ %added, %body ]
  %receiver = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8, !noundef !0
  %valid = icmp ne ptr addrspace(1) %receiver, null
  br i1 %valid, label %range, label %fail
range:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %receiver)
  %ok = icmp ult i32 %i, %len
  br i1 %ok, label %body, label %fail
body:
  %base = getelementptr i8, ptr addrspace(1) %receiver, i64 16
  %addr = getelementptr i32, ptr addrspace(1) %base, i32 %i
  %v = load i32, ptr addrspace(1) %addr, !noundef !0
  %added = add i32 %sum, %v
  %next = add nsw i32 %i, -1
  %more = icmp sgt i32 %i, 0
  br i1 %more, label %loop, label %exit
exit:
  %r = phi i32 [ 0, %length ], [ %added, %body ]
  ret i32 %r
fail:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %holder)]
  ret i32 %r2
}
declare void @unknown()

define i32 @mutated_receiver(ptr addrspace(1) noundef nonnull %holder) {
; CHECK-LABEL: define i32 @mutated_receiver(
; CHECK: %valid{{.*}} = icmp
; CHECK: %ok = icmp ult i32
entry:
  %field = getelementptr i8, ptr addrspace(1) %holder, i64 16
  %array = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8, !noundef !0
  %nonnull = icmp ne ptr addrspace(1) %array, null
  br i1 %nonnull, label %length, label %fail
length:
  %n = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %enter = icmp ne i32 %n, 0
  %start = add nsw i32 %n, -1
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ %start, %length ], [ %next, %body ]
  %sum = phi i32 [ 0, %length ], [ %added, %body ]
  call void @unknown()
  %receiver = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8, !noundef !0
  %valid = icmp ne ptr addrspace(1) %receiver, null
  br i1 %valid, label %range, label %fail
range:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %receiver)
  %ok = icmp ult i32 %i, %len
  br i1 %ok, label %body, label %fail
body:
  %base = getelementptr i8, ptr addrspace(1) %receiver, i64 16
  %addr = getelementptr i32, ptr addrspace(1) %base, i32 %i
  %v = load i32, ptr addrspace(1) %addr, !noundef !0
  %added = add i32 %sum, %v
  %next = add nsw i32 %i, -1
  %more = icmp sgt i32 %i, 0
  br i1 %more, label %loop, label %exit
exit:
  %r = phi i32 [ 0, %length ], [ %added, %body ]
  ret i32 %r
fail:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %holder)]
  ret i32 %r2
}
!0 = !{}
!java-method-compilation = !{}
