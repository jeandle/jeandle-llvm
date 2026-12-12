; RUN: not --crash opt -passes='verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %s 2>&1 | FileCheck %s
; RUN: sed '/^  ; insert sibling poll/a\  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"() ]' %s > %t
; RUN: opt -passes='verify<jeandle-safepoint-coverage>,verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %t
; CHECK: loop with header 'sibling' in function 'mismatch_caller' has an uncovered backedge path

; The medium vector kernel is bounded even if its loads keep matching.
; A sibling Java loop still needs a poll in IR from an older frontend.
declare hotspotcc void @jeandle.safepoint_poll()

define void @mismatch_caller(ptr %array, i4 %last, ptr %flag) "java-method" {
entry:
  br label %window
window:
  %n = phi i4 [ 0, %entry ], [ %next, %matched ]
  %i = zext i4 %n to i64
  %offset = shl i64 %i, 4
  %address = getelementptr i8, ptr %array, i64 %offset
  %vector = load <16 x i8>, ptr %address, align 1
  %different = icmp ne <16 x i8> %vector, zeroinitializer
  %bits = bitcast <16 x i1> %different to i16
  %hit = icmp ne i16 %bits, 0
  br i1 %hit, label %sibling, label %matched
matched:
  %next = add i4 %n, 1
  %done = icmp eq i4 %n, %last
  br i1 %done, label %sibling, label %window
sibling:
  ; insert sibling poll
  %retry = load volatile i1, ptr %flag
  br i1 %retry, label %sibling, label %exit
exit:
  ret void
}

!java-method-compilation = !{}
!skip-safepoint-coverage-verifier = !{}
