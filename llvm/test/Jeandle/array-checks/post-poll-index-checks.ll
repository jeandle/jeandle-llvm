; RUN: opt -passes='jeandle-check-optimization,safepoint-poll-elimination' -jeandle-loop-strip-mining-iter=0 -verify-each -S %s | FileCheck %s --check-prefix=BEFORE --implicit-check-not='call hotspotcc void @jeandle.safepoint_poll'
; RUN: opt -passes='jeandle-check-optimization,safepoint-poll-elimination,jeandle-late-check-optimization' -jeandle-loop-strip-mining-iter=0 -verify-each -S %s | FileCheck %s --check-prefix=AFTER --implicit-check-not='call hotspotcc void @jeandle.safepoint_poll'
; RUN: opt -passes='jeandle-check-optimization,safepoint-poll-elimination,jeandle-late-check-optimization' -jeandle-late-check-optimization=false -jeandle-loop-strip-mining-iter=0 -verify-each -S %s | FileCheck %s --check-prefix=BEFORE --implicit-check-not='call hotspotcc void @jeandle.safepoint_poll'
;
; The array length is invariant before poll removal; the field offset is not.
; Removing counted polls exposes a new affine start for the late pipeline.
; A callback that can change the field must keep the checked accesses.

declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(read)
declare i32 @llvm.experimental.deoptimize.i32(...)
declare hotspotcc void @jeandle.safepoint_poll()
declare void @change_offset(ptr)

define i32 @field_offset(ptr addrspace(1) noundef nonnull %array, ptr noundef nonnull %field, i32 noundef range(i32 0, 129) %n) "java-method" {
; BEFORE-LABEL: define i32 @field_offset(
; BEFORE: %length = call i32 @jeandle.arraylength
; BEFORE: loop{{.*}}:
; BEFORE: %offset = load atomic i32
; BEFORE: %ok = icmp ult i32
; AFTER-LABEL: define i32 @field_offset(
; AFTER: %offset = load atomic i32
; AFTER: {{^loop:}}
; AFTER-NOT: icmp
; AFTER: %v = load atomic i32
; AFTER-NOT: icmp
; AFTER: %[[LIMIT:.*]] = icmp ult i32 %next, %exit.mainloop.at
; AFTER-NEXT: br i1 %[[LIMIT]], label %loop, label %main.exit.selector
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %sum = phi i32 [ 0, %entry ], [ %added, %body ]
  %offset = load atomic i32, ptr %field unordered, align 4, !noundef !0
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  %address = getelementptr i32, ptr addrspace(1) %base, i32 %index
  %v = load atomic i32, ptr addrspace(1) %address unordered, align 4, !noundef !0
  %added = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %next, i32 %added)]
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit, !prof !1
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %body ]
  ret i32 %result
fail:
  %deopt = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %array, i32 %i, i32 %sum)]
  ret i32 %deopt
}

define i32 @mutating_offset(ptr addrspace(1) noundef nonnull %array, ptr noundef nonnull %field, i32 noundef range(i32 0, 129) %n) "java-method" {
; BEFORE-LABEL: define i32 @mutating_offset(
; BEFORE: %offset = load atomic i32
; BEFORE: %ok = icmp ult i32
; AFTER-LABEL: define i32 @mutating_offset(
; AFTER: loop{{.*}}:
; AFTER: call void @change_offset
; AFTER: %offset = load atomic i32
; AFTER: %ok = icmp ult i32
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %sum = phi i32 [ 0, %entry ], [ %added, %body ]
  call void @change_offset(ptr %field)
  %offset = load atomic i32, ptr %field unordered, align 4, !noundef !0
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  %address = getelementptr i32, ptr addrspace(1) %base, i32 %index
  %v = load atomic i32, ptr addrspace(1) %address unordered, align 4, !noundef !0
  %added = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i32 %next, i32 %added)]
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit, !prof !1
exit:
  %result = phi i32 [ 0, %entry ], [ %added, %body ]
  ret i32 %result
fail:
  %deopt = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %array, i32 %i, i32 %sum)]
  ret i32 %deopt
}

!0 = !{}
!1 = !{!"branch_weights", i32 63, i32 1}
!java-method-compilation = !{}
