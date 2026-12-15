; RUN: opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s
; RUN: sed -e 's/icmp sgt/icmp ugt/g' -e 's/icmp slt/icmp ult/g' %s | opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,verify<jeandle-safepoint-coverage>' -S | FileCheck %s
; RUN: sed 's/i32 4095/i32 4/' %s | opt -verify-each -passes='loop-simplify,lcssa,safepoint-strip-mining' -S | FileCheck %s --check-prefix=SHORT

; RUN: sed 's/br i1 %%positive, label %loop, label %exit/br label %loop/; /result =/s/\[ 0, %entry \], \[ %%sum, %loop \]/[ %%sum, %loop ]/' %s | opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,verify<jeandle-safepoint-coverage>' -S | FileCheck %s --check-prefix=POST
; RUN: sed 's/icmp slt/icmp ult/g; s/br i1 %%positive, label %loop, label %exit/br label %loop/; /result =/s/\[ 0, %entry \], \[ %%sum, %loop \]/[ %%sum, %loop ]/' %s | opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,verify<jeandle-safepoint-coverage>' -S | FileCheck %s --check-prefix=UPOST
; UPOST: [[TEST:%.*]] = icmp ult i32 %outer.iv, %n
; UPOST: %outer.batch.last.valid = select i1 [[TEST]], i32 %outer.batch.last, i32 0
; POST: %outer.batch.last.valid = select i1 {{.*}}, i32 %outer.batch.last, i32 0
; POST: %outer.batch.chunk = call i32 @llvm.umin.i32(i32 %outer.batch.last.valid, i32 2999)

declare hotspotcc void @jeandle.safepoint_poll()

; With a variable end, the last increment can pass the bound. Count
; ceil((end - base) / 3) iterations without rounding up the signed IV.
define i32 @stride(ptr %a, i32 noundef %n) "java-method" {
; CHECK-LABEL: @stride(
; CHECK: %inner.tick = phi i32
; CHECK: %next = add nuw nsw i32 %iv, 3
; CHECK: %inner.tick.next = add nuw nsw i32 %inner.tick, 1
; CHECK: %more = icmp ne i32 %inner.tick.next, %outer.batch.trips
; CHECK: %outer.batch.dist = sub i32 %n, %outer.iv
; CHECK: %outer.batch.last = sub i32 %outer.batch.dist, 1
; CHECK: %outer.batch.chunk = call i32 @llvm.umin.i32(i32 %outer.batch.last, i32 2999)
; CHECK: %outer.batch.backedges = udiv i32 %outer.batch.chunk, 3
; CHECK: %outer.batch.trips = add nuw nsw i32 %outer.batch.backedges, 1
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #{{[0-9]+}} [ "deopt"(i32 %outer.iv.next
; SHORT-LABEL: @stride(
; SHORT-NOT: inner.tick
; SHORT: %more = icmp slt i32 %next, %outer.inner.limit
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %exit
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %acc = phi i32 [ 0, %entry ], [ %sum, %loop ]
  %p = getelementptr i32, ptr %a, i32 %iv
  %x = load i32, ptr %p
  %sum = add i32 %acc, %x
  %next = add nuw nsw i32 %iv, 3
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next, i32 %sum) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit, !prof !0
exit:
  %result = phi i32 [ 0, %entry ], [ %sum, %loop ]
  ret i32 %result
}

!0 = !{!"branch_weights", i32 4095, i32 1}
!java-method-compilation = !{}
