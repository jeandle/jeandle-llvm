; REQUIRES: native
; RUN: opt -passes='jeandle-array-length-optimization' -verify-each -S %s -o %t.ll
; RUN: FileCheck %s < %t.ll
; RUN: %python -c "import subprocess; a=subprocess.run(['lli','%s']).returncode; b=subprocess.run(['lli','%t.ll']).returncode; assert a == b == 4, (a,b)"

; A current-iteration read and equality guard say nothing about the array
; retained by a PHI from an earlier iteration. The two epochs have lengths
; four and eight, respectively, and the result must remain four.
; CHECK-LABEL: define i32 @epoch(
; CHECK: %lf = call i32 @jeandle.arraylength
; CHECK: use:
; CHECK-NEXT: %actual = call i32 @jeandle.arraylength
; CHECK-NEXT: ret i32 %actual

@a = addrspace(1) global i32 8
@short = addrspace(1) global i32 4
@long = addrspace(1) global i32 8
@slot = global ptr addrspace(1) @short
define i32 @jeandle.arraylength(ptr addrspace(1) %p) nounwind {
 %n = load i32, ptr addrspace(1) %p
 ret i32 %n
}
define void @advance() {
 store ptr addrspace(1) @long, ptr @slot
 ret void
}
define i32 @main() {
 %r = call i32 @epoch(ptr addrspace(1) @a, ptr @slot, i1 true)
 ret i32 %r
}
define i32 @epoch(ptr addrspace(1) noundef %a, ptr %slot, i1 %more) {
entry:
  %la = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %a8 = icmp eq i32 %la, 8
  br i1 %a8, label %loop, label %exit
loop:
  %cur = phi ptr addrspace(1) [ %a, %entry ], [ %fresh, %latch ]
  %fresh = load ptr addrspace(1), ptr %slot
  %lf = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %fresh)
  %f8 = icmp eq i32 %lf, 8
  br i1 %f8, label %use, label %latch
use:
  %actual = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %cur)
  ret i32 %actual
latch:
  call void @advance()
  br i1 %more, label %loop, label %exit
exit:
  ret i32 0
}
!java-method-compilation = !{}
