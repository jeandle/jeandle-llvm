; RUN: opt -passes=jeandle-null-check-elimination -verify-each -S %s | FileCheck %s

; All members of the cycle have a real nonnull source. No block duplication
; is needed, including when a side effect precedes the comparison.
declare void @effect()
define i1 @grounded(ptr noundef nonnull %a, ptr noundef nonnull %b, i1 noundef %again, i1 noundef %choose) {
; CHECK-LABEL: @grounded(
; CHECK: call void @effect()
; CHECK: ret i1 true
entry:
  br label %loop
loop:
  %p = phi ptr [ %a, %entry ], [ %s, %loop ]
  %q = phi ptr [ %b, %entry ], [ %p, %loop ]
  %s = select i1 %choose, ptr %q, ptr %p
  call void @effect()
  %ok = icmp ne ptr %s, null
  br i1 %again, label %loop, label %exit
exit:
  ret i1 %ok
}

define i1 @nullable(ptr noundef nonnull %a, ptr noundef %b, i1 noundef %again) {
; CHECK-LABEL: @nullable(
; CHECK: %ok = icmp ne ptr %p, null
entry:
  br label %loop
loop:
  %p = phi ptr [ %a, %entry ], [ %q, %loop ]
  %q = phi ptr [ %b, %entry ], [ %p, %loop ]
  %ok = icmp ne ptr %p, null
  br i1 %again, label %loop, label %exit
exit:
  ret i1 %ok
}

define i1 @undefined_condition(ptr noundef nonnull %a, ptr noundef nonnull %b, i1 %choose) {
; CHECK-LABEL: @undefined_condition(
; CHECK: %ok = icmp ne ptr %s, null
  %s = select i1 %choose, ptr %a, ptr %b
  %ok = icmp ne ptr %s, null
  ret i1 %ok
}

define i1 @path(ptr noundef %a, ptr noundef %b, i1 noundef %choose) {
; CHECK-LABEL: @path(
; CHECK: good:
; CHECK: ret i1 true
entry:
  %ac = icmp ne ptr %a, null
  %bc = icmp ne ptr %b, null
  %both = and i1 %ac, %bc
  br i1 %both, label %good, label %exit
good:
  %s = select i1 %choose, ptr %a, ptr %b
  %ok = icmp ne ptr %s, null
  ret i1 %ok
exit:
  ret i1 false
}

; A guard of this iteration's fresh value says nothing about the carried value.
define i1 @historical(ptr noundef nonnull %first, ptr %slot, i1 noundef %again) {
; CHECK-LABEL: @historical(
; CHECK: %ok = icmp ne ptr %old, null
entry:
  br label %loop
loop:
  %old = phi ptr [ %first, %entry ], [ %fresh, %good ]
  %fresh = load ptr, ptr %slot, !noundef !1
  %valid = icmp ne ptr %fresh, null
  br i1 %valid, label %good, label %exit
good:
  %ok = icmp ne ptr %old, null
  br i1 %again, label %loop, label %exit
exit:
  %r = phi i1 [ false, %loop ], [ %ok, %good ]
  ret i1 %r
}

; The unreachable self-cycle has no external source.
define i1 @ungrounded() {
; CHECK-LABEL: @ungrounded(
; CHECK: %ok = icmp ne ptr %p, null
entry:
  ret i1 false
cycle:
  %p = phi ptr [ %p, %cycle ]
  %ok = icmp ne ptr %p, null
  br label %cycle
}
!java-method-compilation = !{!0}
!0 = !{}
!1 = !{}

define i1 @paired(ptr noundef %a, ptr noundef %b) {
; CHECK-LABEL: @paired(
; CHECK: good:
; CHECK: ret i1 true
entry:
  %az = icmp eq ptr %a, null
  %bz = icmp eq ptr %b, null
  %both = and i1 %az, %bz
  br i1 %both, label %exit, label %good
good:
  %p = select i1 %az, ptr %b, ptr %a
  %ok = icmp ne ptr %p, null
  ret i1 %ok
exit:
  ret i1 false
}

define i1 @paired_wrong_arm(ptr noundef %a, ptr noundef %b) {
; CHECK-LABEL: @paired_wrong_arm(
; CHECK: ret i1 %ok
entry:
  %az = icmp eq ptr %a, null
  %bz = icmp eq ptr %b, null
  %both = and i1 %az, %bz
  br i1 %both, label %exit, label %good
good:
  %p = select i1 %az, ptr %a, ptr %b
  %ok = icmp ne ptr %p, null
  ret i1 %ok
exit:
  ret i1 false
}

define i1 @paired_join(ptr noundef %a, ptr noundef %b, i1 noundef %skip) {
; CHECK-LABEL: @paired_join(
; CHECK: ret i1 %ok
entry:
  %az = icmp ne ptr %a, null
  br i1 %skip, label %join, label %test
test:
  %bz = icmp ne ptr %b, null
  %either = or i1 %az, %bz
  br i1 %either, label %join, label %exit
join:
  %p = select i1 %az, ptr %a, ptr %b
  %ok = icmp ne ptr %p, null
  ret i1 %ok
exit:
  ret i1 false
}

define i1 @paired_short_circuit(ptr noundef %a, ptr noundef %b) {
; CHECK-LABEL: @paired_short_circuit(
; CHECK: good:
; CHECK: ret i1 true
entry:
  %present = icmp ne ptr %a, null
  %backup = icmp ne ptr %b, null
  %either = select i1 %backup, i1 true, i1 %present
  br i1 %either, label %good, label %exit
good:
  %p = select i1 %present, ptr %a, ptr %b
  %ok = icmp ne ptr %p, null
  ret i1 %ok
exit:
  ret i1 false
}
