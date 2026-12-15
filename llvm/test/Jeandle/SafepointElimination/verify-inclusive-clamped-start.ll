; RUN: opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -disable-output %s
; RUN: sed 's/%limited, 1998/%limited, 2000/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; RUN: sed 's/%base, i32 49/%other, i32 49/' %s | opt -passes='verify<jeandle-lowered-safepoint-coverage>' -jeandle-verify-safepoint-coverage=warn -disable-output 2>&1 | FileCheck %s
; CHECK: loop with header 'inner' in function 'inclusive' has an uncovered backedge

; O3 distributes a fixed offset out of the minimum. An inclusive test
; admits 999 successful continuations when the stride is two.
declare i32 @llvm.umin.i32(i32, i32)
define void @inclusive(i32 noundef %base, i32 noundef %other, ptr %out) "java-method" {
entry:
  %limited = call i32 @llvm.umin.i32(i32 %base, i32 49)
  %limit = add nuw nsw i32 %limited, 1998
  br label %inner
inner:
  %iv = phi i32 [%base, %entry], [%next, %inner]
  store volatile i32 %iv, ptr %out
  %next = add nuw nsw i32 %iv, 2
  %done = icmp samesign ugt i32 %next, %limit
  br i1 %done, label %exit, label %inner
exit:
  ret void
}
!java-method-compilation = !{}
