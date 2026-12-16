; RUN: opt -passes='jeandle-invariant-type-checks,jeandle-array-length-optimization' -verify-each -S %s | FileCheck %s

declare ptr @jeandle.load_klass(ptr addrspace(1)) nounwind "gc-leaf-function"
declare i32 @jeandle.arraylength(ptr addrspace(1)) nounwind "gc-leaf-function"
declare void @use(i32, i32)
!java-method-compilation = !{}

; An exact class predicate guards the first access. A zero trip count
; must still bypass both the class test and the array length read.
define void @check(ptr addrspace(1) noundef nonnull %a, i32 %n) {
; CHECK-LABEL: @check(
; CHECK: br i1 %enter
; CHECK: call ptr @jeandle.load_klass
; CHECK: br i1
; CHECK: call i32 @jeandle.arraylength
; CHECK: phi i32
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: call void @use
entry:
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %pre, label %end
pre:
  br label %loop
loop:
  %i = phi i32 [0, %pre], [%next, %body]
  %klass = call ptr @jeandle.load_klass(ptr addrspace(1) %a)
  %ok = icmp eq ptr %klass, inttoptr (i64 4096 to ptr)
  br i1 %ok, label %body, label %wrong
body:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @use(i32 %i, i32 %len)
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %done
wrong:
  ret void
done:
  ret void
end:
  ret void
}

; The class read is conditional and its receiver can be null.
define void @conditional(ptr addrspace(1) noundef %a, i32 %n) {
; CHECK-LABEL: @conditional(
; CHECK: phi i32
; CHECK: call ptr @jeandle.load_klass
; CHECK: call i32 @jeandle.arraylength
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  %execute = icmp eq i32 %i, 42
  br i1 %execute, label %cast, label %latch
cast:
  %klass = call ptr @jeandle.load_klass(ptr addrspace(1) %a)
  %ok = icmp eq ptr %klass, inttoptr (i64 4096 to ptr)
  br i1 %ok, label %body, label %end
body:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @use(i32 %i, i32 %len)
  br label %latch
latch:
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %end
end:
  ret void
}
