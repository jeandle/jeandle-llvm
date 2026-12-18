; REQUIRES: asserts
; RUN: opt -disable-output -mcpu=haswell -debug-only=loop-accesses -passes='print<access-info>,loop-vectorize' %s 2>&1 | FileCheck %s

; A plain loop reuses the analysis already computed for a scalar client.
; CHECK: LAA: Found an analyzable loop: loop
; CHECK-NOT: LAA: Found an analyzable loop:

; Keep the loop unchanged after legality analysis. LV may accept the unordered
; load, but the next scalar client must still see its original cached result.
; RUN: sed '/ = load /{s/load /load atomic /;s/, align/ unordered, align/;}' %s | opt -disable-output -mcpu=haswell -force-target-instruction-cost=0 -debug-only=loop-accesses -passes='print<access-info>,loop-vectorize,print<access-info>' 2>&1 | FileCheck %s --check-prefix=ATOMIC
; ATOMIC: LAA: Found an analyzable loop: loop
; ATOMIC: Report: read with atomic ordering or volatile read
; ATOMIC: LAA: Found an analyzable loop: loop
; ATOMIC-NOT: LAA: Found an analyzable loop:
; ATOMIC: Report: read with atomic ordering or volatile read

target triple = "x86_64-unknown-linux-gnu"
define void @update(ptr %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %inc, %loop ]
  %p = getelementptr inbounds i32, ptr %a, i64 %i
  %v = load i32, ptr %p, align 4
  %sum = add i32 %v, 3
  store i32 %sum, ptr %p, align 4
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit
exit:
  ret void
}
