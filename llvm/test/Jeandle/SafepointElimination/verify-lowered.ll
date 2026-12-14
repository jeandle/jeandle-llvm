; RUN: split-file %s %t
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/covered.ll
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/bypass.ll 2>&1 | FileCheck %s --check-prefix=BYPASS
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/wrong-bit.ll 2>&1 | FileCheck %s --check-prefix=BIT
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/reset.ll 2>&1 | FileCheck %s --check-prefix=RESET
; RUN: not --crash opt -disable-output -passes='verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/irreducible.ll 2>&1 | FileCheck %s --check-prefix=IRREDUCIBLE
; IRREDUCIBLE: irreducible CFG with a poll-free cycle in function 'irreducible'
; IRREDUCIBLE: Jeandle safepoint coverage verification failed
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/unrolled.ll
; RUN: sed 's/add i64 %base, %rem/add i64 %base, 0/' %t/unrolled.ll > %t/misaligned.ll
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/misaligned.ll 2>&1 | FileCheck %s --check-prefix=ALIGN
; ALIGN: loop with header 'main' in function 'unrolled' has an uncovered backedge path
; BYPASS: loop with header 'loop' in function 'bypass' has an uncovered backedge path
; BIT: loop with header 'loop' in function 'wrong_mask' has an uncovered backedge path
; RESET: loop with header 'loop' in function 'unpolled_reset' has an uncovered backedge path

; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -jeandle-loop-strip-mining-iter=4 %t/delayed.ll 2>&1 | FileCheck %s --check-prefix=DELAYED
; DELAYED: loop with header 'loop' in function 'duplicate_counter' has an uncovered backedge path

;--- delayed.ll
; Header PHIs update simultaneously. The values before polling are
; 0, 0, 1, 1, 2, 2, 3, unlike the same-iteration merge in flattened.
declare hotspotcc void @safepoint_handler(ptr)
define void @duplicate_counter(ptr addrspace(2) %pollword, ptr %sink) "java-method" {
entry: br label %loop
loop:
  %count = phi i64 [ 0, %entry ], [ %carry, %loop ], [ 0, %poll ], [ 0, %slow ]
  %carry = phi i64 [ 0, %entry ], [ %next, %loop ], [ 0, %poll ], [ 0, %slow ]
  store volatile i64 %count, ptr %sink
  %next = add nuw i64 %count, 1
  %full = icmp eq i64 %next, 4
  br i1 %full, label %poll, label %loop
poll:
  %word = load volatile i64, ptr addrspace(2) %pollword, !jeandle.poll.word !0
  %bits = and i64 %word, 1
  %none = icmp eq i64 %bits, 0
  br i1 %none, label %loop, label %slow
slow:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"()]
  br label %loop
}
!0 = !{i64 1}

;--- covered.ll
declare hotspotcc void @safepoint_handler(ptr)
define void @flattened(ptr addrspace(2) %pollword) "java-method" {
entry: br label %loop
loop:
  %count = phi i64 [ 0, %entry ], [ %carry, %merge ]
  %next = add nuw i64 %count, 1
  %full = icmp eq i64 %next, 1000
  br i1 %full, label %poll, label %merge
poll:
  %word = load volatile i64, ptr addrspace(2) %pollword, !jeandle.poll.word !0
  %bits = and i64 %word, 1
  %none = icmp eq i64 %bits, 0
  br i1 %none, label %merge, label %slow
slow:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"()]
  br label %merge
merge:
  %carry = phi i64 [ %next, %loop ], [ 0, %poll ], [ 0, %slow ]
  br label %loop
}
!0 = !{i64 1}

;--- bypass.ll
declare hotspotcc void @safepoint_handler(ptr)
define void @bypass(ptr addrspace(2) %pollword, i1 %skip) "java-method" {
entry: br label %loop
loop: br i1 %skip, label %loop, label %poll
poll:
  %word = load volatile i64, ptr addrspace(2) %pollword, !jeandle.poll.word !0
  %armed = trunc i64 %word to i1
  br i1 %armed, label %slow, label %loop
slow:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"()]
  br label %loop
}
!0 = !{i64 1}

;--- wrong-bit.ll
declare hotspotcc void @safepoint_handler(ptr)
define void @wrong_mask(ptr addrspace(2) %pollword) "java-method" {
entry: br label %loop
loop:
  %word = load volatile i64, ptr addrspace(2) %pollword, !jeandle.poll.word !0
  %bits = and i64 %word, 2
  %none = icmp eq i64 %bits, 0
  br i1 %none, label %loop, label %slow
slow:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"()]
  br label %loop
}
!0 = !{i64 1}

;--- reset.ll
declare hotspotcc void @safepoint_handler(ptr)
define void @unpolled_reset(ptr addrspace(2) %pollword, i1 %skip) "java-method" {
entry: br label %loop
loop:
  %count = phi i64 [ 0, %entry ], [ %carry, %merge ]
  %next = add nuw i64 %count, 1
  %full = icmp eq i64 %next, 1000
  br i1 %full, label %reset, label %merge
reset: br i1 %skip, label %poll, label %merge
poll:
  %word = load volatile i64, ptr addrspace(2) %pollword, !jeandle.poll.word !0
  %armed = trunc i64 %word to i1
  br i1 %armed, label %slow, label %merge
slow:
  call hotspotcc void @safepoint_handler(ptr null) ["deopt"()]
  br label %merge
merge:
  %carry = phi i64 [ %next, %loop ], [ 0, %poll ], [ 0, %reset ], [ 0, %slow ]
  br label %loop
}
!0 = !{i64 1}

;--- irreducible.ll
define void @irreducible(i1 %side, i1 %back) "java-method" {
entry: br i1 %side, label %a, label %b
a: br label %b
b: br i1 %back, label %a, label %exit
exit: ret void
}

;--- unrolled.ll
; With an unknown base, the merged IV start obscures SCEV's constant maximum.
; Both incoming edges must supply the same remainder-adjusted start.
define void @unrolled(i64 noundef %base, i64 noundef %n, ptr %out) "java-method" {
entry:
  %chunk = and i64 %n, 511
  %end = add i64 %base, %chunk
  %rem = and i64 %chunk, 7
  %zero = icmp eq i64 %rem, 0
  br i1 %zero, label %preheader, label %prologue
prologue:
  %adjusted = add i64 %base, %rem
  br label %preheader
preheader:
  %start = phi i64 [ %base, %entry ], [ %adjusted, %prologue ]
  %large = icmp uge i64 %chunk, 8
  br i1 %large, label %main, label %exit
main:
  %iv = phi i64 [ %start, %preheader ], [ %next, %main ]
  store volatile i64 %iv, ptr %out
  %next = add i64 %iv, 8
  %done = icmp eq i64 %next, %end
  br i1 %done, label %exit, label %main
exit: ret void
}
