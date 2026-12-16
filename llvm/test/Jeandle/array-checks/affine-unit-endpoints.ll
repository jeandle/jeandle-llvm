; REQUIRES: native
; RUN: opt -passes='loop-simplify,lcssa,jeandle-affine-check-versioning,verify<loops>,verify<domtree>' -verify-each -S %s -o %t
; RUN: FileCheck %s < %t
; RUN: lli %s
; RUN: lli %t
;
; A signed index test can succeed for negative IVs. The unsigned entry
; guard must leave those iterations, and non-progressing endpoints, to the
; original checked loop. Return the number of successful visits plus 100
; on a range exit. The independent cap makes a missed exit observable.
define i32 @scan(i32 noundef %start, i32 noundef %end, i32 noundef range(i32 0, -2147483648) %length) {
; CHECK-LABEL: define i32 @scan(
; CHECK: icmp ult i32 %start, %end
; CHECK: icmp ule i32 %end, %length
; CHECK: br i1 {{.*}}, label %loop.affine.fast, label %{{.*}}affine.slow
; CHECK: %ok.affine.slow = icmp slt i32 %i.affine.slow, %length
; CHECK: loop:
; CHECK: br i1 true, label %body,
entry:
  br label %loop

loop:
  %i = phi i32 [ %start, %entry ], [ %next, %latch ]
  %visits = phi i32 [ 0, %entry ], [ %count, %latch ]
  %ok = icmp slt i32 %i, %length
  br i1 %ok, label %body, label %fail

body:
  %count = add i32 %visits, 1
  %stop = icmp eq i32 %count, 8
  br i1 %stop, label %exhausted, label %latch

latch:
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, %end
  br i1 %done, label %exit, label %loop

fail:
  %error = add i32 %visits, 100
  ret i32 %error

exhausted:
  ret i32 -1

exit:
  ret i32 %count
}

define i32 @main() {
  %inside = call i32 @scan(i32 1, i32 4, i32 4)
  %equal = call i32 @scan(i32 1, i32 1, i32 4)
  %negative.end = call i32 @scan(i32 2, i32 -1, i32 4)
  %negative.start = call i32 @scan(i32 -2, i32 1, i32 4)
  %high = call i32 @scan(i32 2147483646, i32 2147483647, i32 2147483647)
  %low = call i32 @scan(i32 -2147483648, i32 -2147483646, i32 0)
  %empty = call i32 @scan(i32 0, i32 1, i32 0)
  %a = icmp eq i32 %inside, 3
  %b = icmp eq i32 %equal, 103
  %c = icmp eq i32 %negative.end, 102
  %d = icmp eq i32 %negative.start, 3
  %e = icmp eq i32 %high, 1
  %f = icmp eq i32 %low, 2
  %g = icmp eq i32 %empty, 100
  %ab = and i1 %a, %b
  %cd = and i1 %c, %d
  %ef = and i1 %e, %f
  %abcd = and i1 %ab, %cd
  %efg = and i1 %ef, %g
  %pass = and i1 %abcd, %efg
  %result = select i1 %pass, i32 0, i32 1
  ret i32 %result
}

!java-method-compilation = !{}
