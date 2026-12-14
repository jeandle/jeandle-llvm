; RUN: split-file %s %t
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/clamp.ll
; RUN: sed 's/%end.wide = sext i32 %limit to i64/%end.wide = add i64 %wide, 0/' %t/clamp.ll > %t/wrap.ll
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/wrap.ll 2>&1 | FileCheck %s --check-prefix=WRAP
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/truncated.ll
; RUN: sed -e 's/i64 noundef %raw, ptr/i64 noundef range(i64 4294967296, 4294967808) %raw, ptr/' -e 's/trunc nuw i64 %cap/trunc i64 %raw/' -e 's/icmp uge i64 %cap/icmp uge i64 %raw/' %t/truncated.ll > %t/high-bits.ll
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %t/high-bits.ll 2>&1 | FileCheck %s --check-prefix=WIDTH
; RUN: not --crash opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -jeandle-safepoint-max-work=146 %t/budget.ll 2>&1 | FileCheck %s --check-prefix=BUDGET
; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn %t/budget.ll 2>&1 | FileCheck %s --check-prefix=FULL
; BUDGET: coverage not verified for 'many_exits': analysis budget exhausted
; BUDGET: Jeandle safepoint coverage verification incomplete
; FULL: loop with header 'head' in function 'many_exits' has an uncovered backedge path
; WRAP: loop with header 'body' in function 'clamp' has an uncovered backedge path
; WIDTH: loop with header 'main' in function 'truncated' has an uncovered backedge path

;--- clamp.ll
declare i64 @llvm.smin.i64(i64, i64)
define void @clamp(i32 %base, i32 %limit, i64 %wide, ptr %out) "java-method" {
entry:
  %base.wide = sext i32 %base to i64
  %end.wide = sext i32 %limit to i64
  %remaining = sub i64 %end.wide, %base.wide
  %chunk = call i64 @llvm.smin.i64(i64 %remaining, i64 1000)
  %delta = trunc i64 %chunk to i32
  %end = add i32 %base, %delta
  br label %body
body:
  %i = phi i32 [ %base, %entry ], [ %next, %body ]
  store volatile i32 %i, ptr %out
  %next = add nsw i32 %i, 1
  %more = icmp slt i32 %next, %end
  br i1 %more, label %body, label %exit
exit: ret void
}
; The wide variant can wrap to a distant upper limit. For base INT_MIN and
; wide -4294967297, the truncation and addition produce -1.

;--- truncated.ll
declare i64 @llvm.smin.i64(i64, i64)
declare i32 @llvm.umax.i32(i32, i32)
define void @truncated(i64 noundef %base, i64 noundef %raw, ptr %out) "java-method" {
entry:
  %cap = call i64 @llvm.smin.i64(i64 %raw, i64 511)
  %count = trunc nuw i64 %cap to i32
  %chunk = call i32 @llvm.umax.i32(i32 %count, i32 1)
  %low = trunc i64 %base to i32
  %end = add i32 %low, %chunk
  %rem = and i32 %chunk, 7
  %zero = icmp eq i32 %rem, 0
  br i1 %zero, label %preheader, label %prologue
prologue:
  %wide.rem = zext i32 %rem to i64
  %adjusted = add i64 %base, %wide.rem
  br label %preheader
preheader:
  %start = phi i64 [ %base, %entry ], [ %adjusted, %prologue ]
  %large = icmp uge i64 %cap, 8
  br i1 %large, label %main, label %exit
main:
  %iv = phi i64 [ %start, %preheader ], [ %next, %main ]
  store volatile i64 %iv, ptr %out
  %next = add i64 %iv, 8
  %tested = trunc i64 %next to i32
  %done = icmp eq i32 %tested, %end
  br i1 %done, label %exit, label %main
exit: ret void
}
; In the high-bits variant, 2^32 passes the wide guard, but the main loop
; starts at its endpoint and must wrap all the way around to reach it again.

;--- budget.ll
; Each of six exits can require examining all six header PHIs.
define void @many_exits(i32 %x) "java-method" {
entry: br label %head
head:
  %p0 = phi i32 [0, %entry], [%x, %back]
  %p1 = phi i32 [1, %entry], [%x, %back]
  %p2 = phi i32 [2, %entry], [%x, %back]
  %p3 = phi i32 [3, %entry], [%x, %back]
  %p4 = phi i32 [4, %entry], [%x, %back]
  %p5 = phi i32 [5, %entry], [%x, %back]
  %c0 = icmp eq i32 %x, 0
  br i1 %c0, label %exit, label %b1
b1:
  %c1 = icmp eq i32 %x, 1
  br i1 %c1, label %exit, label %b2
b2:
  %c2 = icmp eq i32 %x, 2
  br i1 %c2, label %exit, label %b3
b3:
  %c3 = icmp eq i32 %x, 3
  br i1 %c3, label %exit, label %b4
b4:
  %c4 = icmp eq i32 %x, 4
  br i1 %c4, label %exit, label %back
back:
  %c5 = icmp eq i32 %x, 5
  br i1 %c5, label %exit, label %head
exit: ret void
}
