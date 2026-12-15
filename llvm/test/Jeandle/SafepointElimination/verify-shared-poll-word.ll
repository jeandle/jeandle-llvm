; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %s
; RUN: sed '/^  %word/s/i64 48/i64 56/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed '/^  %word/s/$/, !jeandle.poll.word !{i64 1}/' %s > %t
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t
; RUN: sed '/^  %word/s/i64 48/i64 56/' %t | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed '/^!0/s/, i64 1}/, i64 2}/' %t | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/and i64 %word, 1/and i64 %word, 2/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/icmp eq i64/icmp ne i64/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/load volatile/load/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed '/^!jeandle.poll.word/d' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed '/^!0/s/, i64 1}/, null}/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/inttoptr (i64 48 to ptr addrspace(2))/undef/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/br i1 %idle, label %loop/br i1 true, label %loop/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; CHECK: loop with header 'loop' in function 'shared' has an uncovered backedge

; O3 can hoist the common volatile load and request test ahead of dispatch
; while the handlers retain their distinct deopt states.
declare hotspotcc void @safepoint_handler(ptr)
define void @shared(ptr %flag) "java-method" {
entry:
  br label %loop
loop:
  %again = load volatile i1, ptr %flag
  %word = load volatile i64, ptr addrspace(2) inttoptr (i64 48 to ptr addrspace(2))
  %bits = and i64 %word, 1
  %idle = icmp eq i64 %bits, 0
  br i1 %again, label %backedge, label %return
backedge:
  br i1 %idle, label %loop, label %slow
slow:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"(i32 12)]
  br label %loop
return:
  br i1 %idle, label %exit, label %slow.exit
slow.exit:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"(i32 16)]
  br label %exit
exit:
  ret void
}

!java-method-compilation = !{}
!jeandle.poll.word = !{!0}
!0 = !{ptr addrspace(2) inttoptr (i64 48 to ptr addrspace(2)), i64 1}
