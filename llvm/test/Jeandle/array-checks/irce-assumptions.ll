; RUN: opt -passes='print<assumptions>,jeandle-check-optimization,print<assumptions>' -verify-each -disable-output %s 2>&1 | FileCheck %s
;
; The Java check pipeline applies IRCE before its own loop versioning.
; The post-loop assumption must be visible to the next consumer.
; CHECK: Cached assumptions for function: checked
; CHECK-NEXT: %valid = icmp ult i32 %x, 8
; CHECK-NEXT: Cached assumptions for function: checked
; CHECK-NEXT: %valid = icmp ult i32 %x, 8
; CHECK-NEXT: %valid.postloop = icmp ult i32 %x.postloop, 8

declare void @llvm.assume(i1)

define i32 @checked(ptr %in, i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %len) {
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %loop, label %empty
empty:
  ret i32 -1
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %x = load volatile i32, ptr %in
  %valid = icmp ult i32 %x, 8
  call void @llvm.assume(i1 %valid)
  %ok = icmp ult i32 %i, %len, !jeandle.range.check !1
  br i1 %ok, label %body, label %fail, !jeandle.range.check !1, !prof !0
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit, !prof !0
fail:
  ret i32 %i
exit:
  ret i32 %next
}

!java-method-compilation = !{}
!0 = !{!"branch_weights", i32 127, i32 1}
!1 = !{i32 7}
