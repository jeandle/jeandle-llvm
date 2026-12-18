; RUN: opt -passes=jeandle-check-optimization -pass-remarks-missed=jeandle-check-facts -verify-each -S %s 2>&1 | FileCheck %s
; CHECK-NOT: retained range check
; CHECK-LABEL: @scalar_score(
; CHECK: icmp ult
; CHECK: ret i1

define i1 @scalar_score(i32 noundef %a, i32 noundef %b) {
  %x = add i32 %a, 23
  %below = icmp ult i32 %x, %b
  ret i1 %below
}

define i32 @score_on_arm(i1 %run, i32 noundef %a) {
  br i1 %run, label %score, label %done
score:
  %low = icmp ult i32 %a, 456
  %points = zext i1 %low to i32
  ret i32 %points
done:
  ret i32 0
}

!java-method-compilation = !{}
