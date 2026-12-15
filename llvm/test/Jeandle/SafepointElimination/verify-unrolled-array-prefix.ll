; RUN: opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal %s
; RUN: sed 's/trunc nuw nsw i64 %advanced/trunc i64 %advanced/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/zext i32 %base/zext i32 %n/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/icmp ult i64 %iv, %len/icmp ult i64 %iv, 4294967295/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/i32 1000)/i32 1001)/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/%base = freeze i32 %raw/%base = add i32 %raw, 0/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s
; RUN: sed 's/uadd.sat.i32(i32 %base/uadd.sat.i32(i32 %n/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s --check-prefix=UNSIGNED
; RUN: sed 's/add nuw nsw i64 %idx, 1/add nsw i64 %idx, -1/' %s | opt -disable-output -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn 2>&1 | FileCheck %s --check-prefix=UNSIGNED
; CHECK: loop with header 'main' in function 'scan' has an uncovered backedge
; UNSIGNED: loop with header 'unsigned' in function 'scan' has an uncovered backedge

declare i32 @llvm.umin.i32(i32, i32)
declare i32 @llvm.uadd.sat.i32(i32, i32)
declare void @llvm.assume(i1)

; Runtime unrolling of a scan with an early exit can leave the bypass PHI
; in i32 and the induction variable of each loop in i64.
define void @scan(i32 %raw, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length, ptr %a, i1 %signed) "java-method" {
entry:
  %base = freeze i32 %raw
  %len = zext nneg i32 %length to i64
  %chunk = call i32 @llvm.umin.i32(i32 %n, i32 1000)
  %limit = add i32 %chunk, %base
  %rem = and i32 %chunk, 3
  %skip = icmp eq i32 %rem, 0
  br i1 %skip, label %join, label %pre
pre:
  %wide = zext i32 %base to i64
  br label %prefix
prefix:
  %idx = phi i64 [ %wide, %pre ], [ %advanced, %prefix ]
  %k = phi i32 [ 0, %pre ], [ %inc, %prefix ]
  %advanced = add nuw nsw i64 %idx, 1
  %inc = add i32 %k, 1
  %done = icmp eq i32 %inc, %rem
  br i1 %done, label %tail, label %prefix
tail:
  %last = trunc nuw nsw i64 %advanced to i32
  br label %join
join:
  %start = phi i32 [ %last, %tail ], [ %base, %entry ]
  %init = zext i32 %start to i64
  %sat = call i32 @llvm.uadd.sat.i32(i32 %base, i32 1000)
  %end = call i32 @llvm.umin.i32(i32 %sat, i32 %n)
  %max = zext i32 %end to i64
  br i1 %signed, label %main, label %unsigned
unsigned:
  %index = phi i64 [ %init, %join ], [ %update, %unsigned ]
  %update = add nuw nsw i64 %index, 4
  %again = icmp ult i64 %update, %max
  br i1 %again, label %unsigned, label %exit
main:
  %iv = phi i64 [ %init, %join ], [ %next, %latch ]
  %valid = icmp ult i64 %iv, %len
  call void @llvm.assume(i1 %valid)
  %addr = getelementptr i32, ptr %a, i64 %iv
  %value = load atomic i32, ptr %addr unordered, align 4
  %break = icmp eq i32 %value, -1
  br i1 %break, label %exit, label %latch
latch:
  %next = add nuw nsw i64 %iv, 4
  %low = trunc nuw i64 %next to i32
  %more = icmp sgt i32 %limit, %low
  br i1 %more, label %main, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
