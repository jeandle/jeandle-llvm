; RUN: opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='function(loop-simplify,lcssa,verify<jeandle-safepoint-coverage>,jeandle-check-loop-unroll-policy),default<O3>,function(verify<jeandle-lowered-safepoint-coverage>)' -disable-output %s
; RUN: opt -passes='loop-simplify,lcssa,jeandle-check-loop-unroll-policy' -verify-each -S %s | FileCheck %s
; RUN: sed -e 's/i32 4095/i32 1/' %s | opt -passes='loop-simplify,lcssa,jeandle-check-loop-unroll-policy' -verify-each -S | FileCheck %s --check-prefix=SKIP
; RUN: sed -e 's/load atomic/load atomic volatile/' %s | opt -passes='loop-simplify,lcssa,jeandle-check-loop-unroll-policy' -verify-each -S | FileCheck %s --check-prefix=SKIP
; RUN: sed 's/@llvm.assume(i1 true)/@llvm.assume(i1 true) convergent/' %s | opt -passes='loop-simplify,lcssa,jeandle-check-loop-unroll-policy' -verify-each -S | FileCheck %s --check-prefix=SKIP
; RUN: opt -jeandle-loop-strip-mining-iter=16 -passes='loop-simplify,lcssa,jeandle-check-loop-unroll-policy' -verify-each -S %s | FileCheck %s --check-prefix=SKIP
; RUN: sed -e 's/"java-method"/optsize "java-method"/' %s | opt -passes='loop-simplify,lcssa,jeandle-check-loop-unroll-policy' -verify-each -S | FileCheck %s --check-prefix=SKIP
; RUN: sed -e 's/label %%poll$/label %%poll, !llvm.loop !3/' %s | opt -passes='loop-simplify,lcssa,jeandle-check-loop-unroll-policy' -verify-each -S | FileCheck %s --check-prefix=SKIP

; A cold implicit null or range guard can already be unrolled by O3.
; RUN: sed -e 's/icmp eq i32 %x, -1$/icmp eq ptr addrspace(1) %%p, null, !jeandle.null.check !0/' -e 's/!prof !2$/!prof !2, !jeandle.null.check !0/' %s | opt -passes='loop-simplify,lcssa,jeandle-check-loop-unroll-policy' -verify-each -S | FileCheck %s --check-prefix=SKIP

; The entry profile describes completed calls. An OSR invocation may
; still have many full batches to run after the first backedge.
define i32 @resume(ptr %a, i32 %start, i32 %n) "jeandle.osr-entry" {
; CHECK-LABEL: define i32 @resume(
; CHECK-NOT: !llvm.loop
; CHECK: ret i32
entry:
  br label %loop
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %loop ]
  %p = getelementptr i32, ptr %a, i32 %i
  %x = load i32, ptr %p, !jeandle.array.access !0
  %next = add i32 %i, 1
  %again = icmp ne i32 %next, %n
  br i1 %again, label %loop, label %exit, !prof !1
exit:
  ret i32 %x
}

define i32 @resume_residual(ptr %a, i32 %start, i32 %n) "jeandle.osr-entry" {
; CHECK-LABEL: define i32 @resume_residual(
; CHECK: !llvm.loop ![[RESIDUAL:[0-9]+]]
entry:
  br label %loop
loop:
  %i = phi i32 [ %start, %entry ], [ %next, %loop ]
  %p = getelementptr i32, ptr %a, i32 %i
  %x = load i32, ptr %p, !jeandle.array.access !0
  %next = add i32 %i, 1
  %again = icmp ne i32 %next, %n
  br i1 %again, label %loop, label %exit, !prof !1, !loop_constrainer.loop.clone !0
exit:
  ret i32 %x
}

declare void @llvm.assume(i1)
declare hotspotcc void @jeandle.safepoint_poll()

; A single cold early return inside a bounded read-only batch. The batch
; poll and each exit's partial sum must remain outside the unrolled body.
declare i32 @llvm.umin.i32(i32, i32)
declare i32 @llvm.umax.i32(i32, i32)
define i32 @scan(ptr addrspace(1) %a, i32 noundef %n) "java-method" {
; CHECK-LABEL: define i32 @scan(
; CHECK: %x.prol = load atomic
; CHECK: loop:
; CHECK-COUNT-4: load atomic
; CHECK-NOT: load atomic
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: ret i32
; SKIP-LABEL: define i32 @scan(
; SKIP: load atomic
; SKIP-NOT: load atomic
; SKIP: ret i32
entry:
  br label %outer
outer:
  %start = phi i32 [ 0, %entry ], [ %next, %poll ]
  %acc = phi i32 [ 0, %entry ], [ %add, %poll ]
  %dist = sub i32 %n, %start
  %positive = call i32 @llvm.umax.i32(i32 %dist, i32 1)
  %count = call i32 @llvm.umin.i32(i32 %positive, i32 1000)
  %end = add i32 %start, %count
  br label %loop
loop:
  %i = phi i32 [ %start, %outer ], [ %next, %latch ]
  %s = phi i32 [ %acc, %outer ], [ %add, %latch ]
  %p = getelementptr i32, ptr addrspace(1) %a, i32 %i
  %x = load atomic i32, ptr addrspace(1) %p unordered, align 4
  call void @llvm.assume(i1 true)
  %stop = icmp eq i32 %x, -1
  br i1 %stop, label %exit, label %latch, !prof !2
latch:
  %add = add i32 %s, %x
  %next = add i32 %i, 1
  %more = icmp ne i32 %next, %end
  br i1 %more, label %loop, label %poll
poll:
  call hotspotcc void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"(i32 %next, i32 %add) ]
  br label %outer
exit:
  ret i32 %s
}

!java-method-compilation = !{}
!0 = !{i32 12}
!1 = !{!"branch_weights", i32 1, i32 1}
!2 = !{!"branch_weights", i32 1, i32 4095}
!3 = distinct !{!3, !4}
!4 = !{!"llvm.loop.unroll.disable"}
; CHECK: ![[RESIDUAL]] = distinct !{![[RESIDUAL]], ![[DISABLE:[0-9]+]]}
; CHECK: ![[DISABLE]] = !{!"llvm.loop.unroll.runtime.disable"}
