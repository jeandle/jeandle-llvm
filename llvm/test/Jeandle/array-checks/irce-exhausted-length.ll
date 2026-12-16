; RUN: opt -passes='jeandle-check-optimization' -verify-each -S %s | FileCheck %s
; RUN: opt -passes='jeandle-check-optimization' -verify-each -S %s | lli
;
; Reaching the checked suffix proves that the next store fails. Keep
; evaluation of the value, including its effects, and the completed prefix.
@writes = global i32 0
@reads = global i32 0

define i32 @copy(i32 noundef %n, i32 noundef range(i32 0, -2147483648) %len) {
; CHECK-LABEL: define i32 @copy(
; CHECK: call i32 @llvm.smin.i32
; CHECK: store volatile i32 {{.*}}, ptr @writes
; CHECK-NOT: store volatile i32 {{.*}}, ptr @writes
; CHECK: store volatile i32 {{.*}}, ptr @reads
; CHECK-NOT: store volatile i32 {{.*}}, ptr @writes
; CHECK-NOT: br i1
; CHECK: }
entry:
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %loop, label %empty
empty:
  ret i32 -1
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  store volatile i32 %i, ptr @reads
  %ok = icmp ult i32 %i, %len, !jeandle.range.check !1
  br i1 %ok, label %body, label %fail, !jeandle.range.check !1, !prof !0
body:
  store volatile i32 %i, ptr @writes
  %next = add i32 %i, 2
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !0
fail:
  ret i32 %i
exit:
  ret i32 -1
}

; The same control pattern with a bound unrelated to the checked length
; still needs a checked suffix. Both a successful and a failing access run.
declare i32 @llvm.umin.i32(i32, i32)
define i32 @partial(i32 noundef %n, i32 noundef %len, i32 noundef %cutoff) {
; CHECK-LABEL: define i32 @partial(
; CHECK: store volatile i32 {{.*}}, ptr @writes
entry:
  %empty = icmp eq i32 %len, 0
  %bound = call i32 @llvm.umin.i32(i32 %n, i32 %cutoff)
  br i1 %empty, label %post, label %prefix
prefix:
  %i = phi i32 [ 0, %entry ], [ %next, %prefix ]
  store volatile i32 %i, ptr @reads
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %bound
  br i1 %again, label %prefix, label %selector
selector:
  %last = phi i32 [ %next, %prefix ]
  %more = icmp ult i32 %last, %n
  br i1 %more, label %post, label %exit
post:
  %start = phi i32 [ 0, %entry ], [ %last, %selector ]
  br label %suffix
suffix:
  %index = phi i32 [ %start, %post ], [ %inc, %body ]
  %ok = icmp ult i32 %index, %len, !jeandle.range.check !1
  br i1 %ok, label %body, label %fail, !jeandle.range.check !1
body:
  store volatile i32 %index, ptr @writes
  %inc = add i32 %index, 1
  %test = icmp ult i32 %inc, %n
  br i1 %test, label %suffix, label %exit, !loop_constrainer.loop.clone !1
fail:
  ret i32 %index
exit:
  ret i32 -1
}

define i32 @main() {
  %a = call i32 @copy(i32 8, i32 5)
  %b = load i32, ptr @reads
  %c = load i32, ptr @writes
  %d = call i32 @copy(i32 8, i32 0)
  %e = call i32 @copy(i32 4, i32 4)
  %f = call i32 @copy(i32 0, i32 0)
  %aa = icmp eq i32 %a, 6
  %bb = icmp eq i32 %b, 6
  %cc = icmp eq i32 %c, 4
  %dd = icmp eq i32 %d, 0
  %ee = icmp eq i32 %e, -1
  %ff = icmp eq i32 %f, -1
  %ab = and i1 %aa, %bb
  %cd = and i1 %cc, %dd
  %ef = and i1 %ee, %ff
  %abcd = and i1 %ab, %cd
  %all = and i1 %abcd, %ef
  %g = call i32 @partial(i32 8, i32 6, i32 2)
  %h = load i32, ptr @writes
  %gg = icmp eq i32 %g, 6
  %hh = icmp eq i32 %h, 5
  %gh = and i1 %gg, %hh
  %good = and i1 %all, %gh
  %result = select i1 %good, i32 0, i32 1
  ret i32 %result
}

!java-method-compilation = !{}
!0 = !{!"branch_weights", i32 127, i32 1}
!1 = !{i32 7}
