; RUN: opt -S -verify-each -mcpu=haswell -passes=loop-vectorize %s | FileCheck %s --check-prefix=WIDE
; RUN: opt -S -verify-each -mcpu=haswell -passes=loop-vectorize -jeandle-vectorize-unordered=false %s | FileCheck %s --implicit-check-not=vector.body
; RUN: sed 's/ gc "hotspotgc"//' %s | opt -S -verify-each -mcpu=haswell -passes=loop-vectorize -jeandle-vectorize-unordered=false | FileCheck %s --check-prefix=WIDE
; RUN: sed '/store atomic/s/unordered/release/' %s | opt -S -verify-each -mcpu=haswell -passes=loop-vectorize | FileCheck %s --implicit-check-not=vector.body
; RUN: sed 's/load atomic/load atomic volatile/' %s | opt -S -verify-each -mcpu=haswell -passes=loop-vectorize | FileCheck %s --implicit-check-not=vector.body

; The parallel-access exception in LAA must not bypass Jeandle's access policy.
; WIDE: vector.body:
; WIDE: load <{{[0-9]+}} x i32>
; WIDE: store <{{[0-9]+}} x i32>
; CHECK: load atomic
; CHECK: store atomic
target triple = "x86_64-unknown-linux-gnu"
define void @update(ptr addrspace(1) %a, i64 %n) gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inc, %loop]
  %p = getelementptr inbounds i32, ptr addrspace(1) %a, i64 %i
  %v = load atomic i32, ptr addrspace(1) %p unordered, align 4, !llvm.access.group !0
  %sum = add i32 %v, 3
  store atomic i32 %sum, ptr addrspace(1) %p unordered, align 4, !llvm.access.group !0
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %n
  br i1 %more, label %loop, label %exit, !llvm.loop !1
exit:
  ret void
}
!0 = distinct !{}
!1 = distinct !{!1, !2}
!2 = !{!"llvm.loop.parallel_accesses", !0}
