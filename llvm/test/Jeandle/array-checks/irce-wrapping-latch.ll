; REQUIRES: native
; RUN: opt -passes=jeandle-check-optimization -verify-each -S %s -o %t
; RUN: FileCheck %s < %t
; RUN: lli %s
; RUN: lli %t
; RUN: opt -passes='default<O3>' -verify-each %t | lli

; Only the first loop can be split. Its latch value wraps to 1 on the
; first iteration. The sibling's call must still execute four times.
@counter = global i32 0
@seen = global i32 0

define void @effect() noinline {
  %old = load volatile i32, ptr @counter
  %inc = add i32 %old, 1
  store volatile i32 %inc, ptr @counter
  ret void
}

define i32 @ranges(i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define i32 @ranges(
; CHECK-NOT: call void @effect()
; CHECK: %test = add i32 %raw, -2147483647
; CHECK: main.exit.selector:
; CHECK-NOT: call void @effect()
; CHECK: call void @effect()
; CHECK-NOT: call void @effect()
; CHECK: %ok.postloop = icmp
; CHECK-NOT: call void @effect()
; CHECK: }
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %loop, label %empty

empty:
  ret i32 -1

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %raw = phi i32 [ -2147483648, %entry ], [ %adv, %body ]
  %x = load volatile i32, ptr @seen
  %ok = icmp ult i32 %i, %len, !jeandle.range.check !1
  br i1 %ok, label %body, label %fail, !jeandle.range.check !1, !prof !0

body:
  %next = add i32 %i, 1
  %adv = add i32 %raw, 1
  %test = add i32 %raw, -2147483647
  %more = icmp slt i32 %test, %limit
  br i1 %more, label %loop, label %sibling, !prof !0

fail:
  ret i32 %i

sibling:
  %j = phi i32 [ 0, %body ], [ %inc, %latch ]
  call void @effect() "statepoint-id"="43"
  %safe = icmp ult i32 %j, %len, !jeandle.range.check !1
  br i1 %safe, label %latch, label %bad, !jeandle.range.check !1, !prof !0

bad:
  ret i32 %j

latch:
  %inc = add i32 %j, 1
  %again = icmp slt i32 %inc, %limit
  br i1 %again, label %sibling, label %exit, !prof !0

exit:
  ret i32 %inc
}

; Only the first two stores succeed. The next index wraps to INT_MIN,
; so the signed loop continues and the unsigned array check fails.
@last = global i32 0

define i32 @stride(i32 noundef %limit, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define i32 @stride(
; CHECK: %next = add {{(nuw )?}}i32 %i, 1073741824
; CHECK-NEXT: {{.*}}icmp ult i32 %next,
; CHECK: main.exit.selector:
; CHECK: icmp slt i32 %next.lcssa, %limit
; CHECK: loop.postloop:
; CHECK: store volatile i32 {{.*}}, ptr @seen
; CHECK-NOT: store volatile
; CHECK-NOT: br i1
; CHECK: }
entry:
  %enter = icmp sgt i32 %limit, 0
  br i1 %enter, label %loop, label %exit

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  store volatile i32 %i, ptr @seen
  %ok = icmp ult i32 %i, %len, !jeandle.range.check !1
  br i1 %ok, label %body, label %fail, !jeandle.range.check !1, !prof !0

body:
  store volatile i32 %i, ptr @last
  %next = add i32 %i, 1073741824
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %loop, label %exit, !prof !0

fail:
  ret i32 %i

exit:
  ret i32 -1
}

define i32 @main() {
  %result = call i32 @ranges(i32 4, i32 4)
  %count = load volatile i32, ptr @counter
  %returned = icmp eq i32 %result, 4
  %called = icmp eq i32 %count, 4
  %sibling.ok = and i1 %returned, %called
  %index = call i32 @stride(i32 2147483647, i32 2147483647)
  %last = load volatile i32, ptr @last
  %seen = load volatile i32, ptr @seen
  %wrapped = icmp eq i32 %index, -2147483648
  %checked = icmp eq i32 %seen, -2147483648
  %stored = icmp eq i32 %last, 1073741824
  %stride.ok = and i1 %wrapped, %checked
  %effects.ok = and i1 %sibling.ok, %stored
  %ok = and i1 %stride.ok, %effects.ok
  %status = select i1 %ok, i32 0, i32 1
  ret i32 %status
}

!java-method-compilation = !{}
!0 = !{!"branch_weights", i32 127, i32 1}
!1 = !{i32 7}
