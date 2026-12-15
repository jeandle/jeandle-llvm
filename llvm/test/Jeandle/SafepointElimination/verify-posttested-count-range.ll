; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=fatal %s
; RUN: sed 's/i64 1, i64 2/i64 0, i64 2/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/i64 1, i64 2/i64 1, i64 3/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/i64 noundef %n/i64 %n/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-loop-strip-mining-iter=2 -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; CHECK: loop with header 'inner' in function 'select_count' has an uncovered backedge

; A post-tested count can fold to a select at small intervals. A count
; that varies between uses can miss the matching iteration.
declare hotspotcc void @jeandle.safepoint_poll()
define void @select_count(i64 noundef %n, ptr %out) "java-method" {
entry:
  br label %outer
outer:
  %base = phi i64 [0, %entry], [%next, %poll]
  %dist = sub nsw i64 %n, %base
  %small = icmp ult i64 %dist, 2
  %count = select i1 %small, i64 1, i64 2
  %next = add nuw nsw i64 %base, %count
  br label %inner
inner:
  %iv = phi i64 [0, %outer], [%inc, %inner]
  store volatile i64 %iv, ptr %out
  %inc = add i64 %iv, 1
  %done = icmp eq i64 %inc, %count
  br i1 %done, label %poll, label %inner
poll:
  call hotspotcc void @jeandle.safepoint_poll() ["deopt"(i64 %next)]
  %again = icmp slt i64 %next, %n
  br i1 %again, label %outer, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
