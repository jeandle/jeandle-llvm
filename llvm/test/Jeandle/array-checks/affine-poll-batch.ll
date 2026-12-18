; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S %s | FileCheck %s --check-prefix=FIXED
; RUN: opt -jeandle-loop-strip-mining-iter=1000 -passes='loop-simplify,lcssa,jeandle-affine-check-versioning,simplifycfg,loop-simplify,lcssa,safepoint-budget-strip-mining,jeandle-late-check-optimization,verify<loops>,verify<domtree>,verify<memoryssa>' -verify-each -S %s | FileCheck %s

; Strip mining redirects the backedge. The already versioned fallback
; still checks every access and must not be versioned a second time.
declare hotspotcc void @jeandle.safepoint_poll()

define i32 @stride(ptr noundef %a, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length, i32 noundef %step) "java-method" {
; CHECK-LABEL: define i32 @stride(
; CHECK: br i1 {{.*}}, label %{{.*}}, label %{{.*}}affine.slow
; CHECK-NOT: affine.slow.affine.slow
; CHECK: %ok.affine.slow = icmp ult
; CHECK-NOT: affine.slow.affine.slow
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK-NOT: affine.slow.affine.slow
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %s = phi i32 [ 0, %entry ], [ %sum, %body ]
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %body, label %fail, !prof !1
body:
  %addr = getelementptr i32, ptr %a, i32 %i
  %v = load atomic i32, ptr %addr unordered, align 4, !jeandle.array.access !0
  %sum = add i32 %s, %v
  %next = add i32 %i, %step
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i32 %sum) ]
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit, !prof !2
fail:
  ret i32 %i
exit:
  ret i32 %sum
}

; A dynamic scale does not give a constant ratio of index to controller
; steps. An independent batch cap can still prove the full index range.
declare void @effect(i32)
define i32 @dynamic_scale(i32 noundef %start, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length, i32 noundef %step, i32 noundef %scale) {
; FIXED-LABEL: define i32 @dynamic_scale(
; FIXED: mul i64 999,
; FIXED: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; FIXED: %ok.affine.slow = icmp ult
; FIXED: loop:
; FIXED: br i1 true, label %body,
; FIXED: %next = add i32 %i, %step
; FIXED: br i1 %more, label %tick,
entry:
  %skip = icmp sge i32 %start, %limit
  br i1 %skip, label %exit, label %ph
ph:
  br label %batch
batch:
  %base = phi i32 [ %start, %ph ], [ %next, %poll ]
  br label %loop
loop:
  %t = phi i64 [ 0, %batch ], [ %inc, %tick ]
  %i = phi i32 [ %base, %batch ], [ %next, %tick ]
  call void @effect(i32 %i)
  %idx = mul i32 %i, %scale
  %ok = icmp ult i32 %idx, %length
  br i1 %ok, label %body, label %fail, !prof !1
body:
  %next = add i32 %i, %step
  %more = icmp sgt i32 %limit, %next
  br i1 %more, label %tick, label %exit, !prof !2
tick:
  %inc = add nuw nsw i64 %t, 1
  %again = icmp ult i64 %inc, 1000
  br i1 %again, label %loop, label %poll, !prof !2
poll:
  call void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"(i32 %next) ]
  br label %batch
fail:
  ret i32 %i
exit:
  ret i32 -1
}

; The sole predecessor of the tick may be the checked access itself.
; Do not exclude this check when there is no recognized natural bound.
define i32 @last_check(i32 noundef %start, i32 noundef range(i32 0, -2147483648) %length, i32 noundef %step) {
; FIXED-LABEL: define i32 @last_check(
; FIXED: mul i64 999,
; FIXED: br i1 {{.*}}, label %loop.affine.fast, label %loop.affine.fast.affine.slow
; FIXED: %ok.affine.slow = icmp ult
; FIXED: loop:
; FIXED: br i1 true, label %tick,
entry:
  br label %batch
batch:
  %base = phi i32 [ %start, %entry ], [ %next, %poll ]
  br label %loop
loop:
  %t = phi i64 [ 0, %batch ], [ %inc, %tick ]
  %i = phi i32 [ %base, %batch ], [ %next, %tick ]
  call void @effect(i32 %i)
  %next = add i32 %i, %step
  %ok = icmp ult i32 %i, %length
  br i1 %ok, label %tick, label %fail, !prof !1
tick:
  %inc = add nuw nsw i64 %t, 1
  %again = icmp ult i64 %inc, 1000
  br i1 %again, label %loop, label %poll, !prof !2
poll:
  call void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"(i32 %next) ]
  br label %batch
fail:
  ret i32 %i
}

!0 = !{}
!1 = !{!"branch_weights", i32 1048575, i32 1}
!2 = !{!"branch_weights", i32 1023, i32 1}
!java-method-compilation = !{}
