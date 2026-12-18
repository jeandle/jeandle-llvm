; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S %s | FileCheck %s --check-prefix=EARLY
; RUN: sed 's/i32 1, i32 1}/i32 1048575, i32 1}/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=COLD
; RUN: sed -e 's/i32 127, i32 1}/i32 1048575, i32 1}/' -e 's/i32 1, i32 1}/i32 127, i32 1}/' %s | opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning' -verify-each -S | FileCheck %s --check-prefix=LATE
;
; Half the visits to the header fail before the latch. A hot backedge
; conditional on reaching the latch does not pay for either entry guard.
; EARLY-LABEL: @scan(
; EARLY-NOT: udiv
; EARLY-NOT: affine.fast
; EARLY: br i1 %ok, label %body, label %fail
; With very few failures per invocation, use division-free endpoints.
; COLD-LABEL: @scan(
; COLD-NOT: udiv
; COLD: loop.affine.fast:
; COLD: br i1 true, label %body, label %fail
; A small failure rate per visit can still mean most invocations fail
; after a long valid prefix. The checked suffix must resume at that index.
; LATE-LABEL: @scan(
; LATE: udiv i32
; LATE: br i1 true, label %body, label %fail
; LATE: loop.postloop:
; LATE: icmp ult i32

define i32 @scan(i32 noundef %scale, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %length) {
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %preheader, label %empty
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %body ]
  %x = mul i32 %i, %scale
  %ok = icmp ult i32 %x, %length
  br i1 %ok, label %body, label %fail, !prof !0
body:
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %limit
  br i1 %again, label %loop, label %exit, !prof !1
fail:
  ret i32 %i
exit:
  ret i32 %next
empty:
  ret i32 0
}

!0 = !{!"branch_weights", i32 1, i32 1}
!1 = !{!"branch_weights", i32 127, i32 1}
!java-method-compilation = !{}
