; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/i32 %diff, 21/i32 %diff, 20/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/2999/32767/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'loop' in function 'strided' has an uncovered backedge

; InstCombine can narrow the division and guard the distance directly.
; For diff == 20 a group of eight would count to zero and wrap around.
declare i32 @llvm.umin.i32(i32, i32)
declare hotspotcc void @jeandle.safepoint_poll()

define void @strided(i32 noundef %end) "java-method" {
entry:
  br label %outer
outer:
  %start = phi i32 [ 0, %entry ], [ %resume, %poll ]
  %diff = sub i32 %end, %start
  %cap = call i32 @llvm.umin.i32(i32 %diff, i32 2999)
  %small = trunc nuw nsw i32 %cap to i16
  %backedges = udiv i16 %small, 3
  %wide = zext nneg i16 %backedges to i32
  %visits = add nuw nsw i32 %wide, 1
  %short = icmp ult i32 %diff, 21
  br i1 %short, label %exit, label %ph
ph:
  %aligned = and i32 %visits, 4088
  br label %loop
loop:
  %i = phi i32 [0, %ph], [%next, %loop]
  %next = add i32 %i, 8
  %done = icmp eq i32 %next, %aligned
  br i1 %done, label %poll, label %loop
poll:
  %advance = mul nuw nsw i32 %visits, 3
  %resume = add i32 %advance, %start
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %resume) ]
  br label %outer
exit:
  ret void
}
!java-method-compilation = !{}
