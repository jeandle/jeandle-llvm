; RUN: opt -passes='jeandle-check-optimization,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/length-type.cblog -verify-each -S %s | FileCheck %s
; RUN: opt -passes=jeandle-array-length-optimization -jeandle-vm-callback-log=%S/Inputs/length-type.cblog -verify-each -S %s | FileCheck %s --check-prefix=GUARD
;
; A common guarded length should survive scalar cleanup and leave both
; copies eligible for predication, even across a call with side effects.
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
declare range(i32 0, -2147483648) noundef i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(argmem: read)
declare void @effect(i32)

define i32 @repeated(ptr addrspace(1) noundef nonnull "java-klass"="101" %a, i32 noundef %n) {
; CHECK-LABEL: define i32 @repeated(
; CHECK: call i32 @jeandle.arraylength
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK-NOT: @llvm.umin
; CHECK: call void @effect(i32 %i)
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK-NOT: @llvm.umin
; CHECK: call void @effect(i32 %j)
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK-NOT: postloop
; CHECK: }
entry:
  %positive = icmp sgt i32 %n, 0
  br i1 %positive, label %loop, label %outer
loop:
  %i = phi i32 [0, %entry], [%next, %body]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %ok = icmp ult i32 %i, %length
  %wc = call i1 @llvm.experimental.widenable.condition()
  %check = and i1 %ok, %wc
  br i1 %check, label %body, label %fail, !prof !0
body:
  call void @effect(i32 %i)
  %next = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %next, %n
  br i1 %done, label %outer, label %loop, !prof !1
outer:
  call void @effect(i32 -1)
  br i1 %positive, label %loop2, label %exit
loop2:
  %j = phi i32 [0, %outer], [%next2, %body2]
  %length2 = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %ok2 = icmp ult i32 %j, %length2
  %wc2 = call i1 @llvm.experimental.widenable.condition()
  %check2 = and i1 %ok2, %wc2
  br i1 %check2, label %body2, label %fail2, !prof !0
body2:
  call void @effect(i32 %j)
  %next2 = add nuw nsw i32 %j, 1
  %done2 = icmp eq i32 %next2, %n
  br i1 %done2, label %exit, label %loop2, !prof !1
exit:
  ret i32 0
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %a, i32 %n, i32 %i)]
  ret i32 %r
fail2:
  %r2 = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %a, i32 %n, i32 %j)]
  ret i32 %r2
}
!0 = !{!"branch_weights", i32 1048575, i32 1}
!1 = !{!"branch_weights", i32 1, i32 127}
!java-method-compilation = !{}

; Once the first positive trip has passed its endpoint check, a later
; copy using the same guard and bound must pass. A different bound can fail.
define i32 @repeat_entry(ptr addrspace(1) noundef nonnull "java-klass"="101" %a, i32 noundef %n, i32 noundef %m) {
; GUARD-LABEL: define i32 @repeat_entry(
; GUARD: entry:
; GUARD: %length = call i32 @jeandle.arraylength
; GUARD: first:
; GUARD: br i1 %bad, label %fail, label %middle
; GUARD: second:
; GUARD: br i1 false, label %fail, label %last
; GUARD: third:
; GUARD: br i1 %other, label %fail, label %exit
entry:
  %run = icmp sgt i32 %n, 0
  br i1 %run, label %first, label %middle
first:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %bad = icmp ugt i32 %n, %length
  br i1 %bad, label %fail, label %middle
middle:
  call void @effect(i32 0)
  br i1 %run, label %second, label %last
second:
  %length2 = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %again = icmp ugt i32 %n, %length2
  br i1 %again, label %fail, label %last
last:
  call void @effect(i32 1)
  br i1 %run, label %third, label %exit
third:
  %length3 = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %other = icmp ugt i32 %m, %length3
  br i1 %other, label %fail, label %exit
exit:
  ret i32 0
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %a)]
  ret i32 %r
}

; Independent entry conditions may take different edges. The second read
; can be the first one, even if both checks use the same endpoint.
define i32 @different_guards(ptr addrspace(1) noundef nonnull "java-klass"="101" %a, i32 noundef %n, i1 noundef %run, i1 noundef %retry) {
; GUARD-LABEL: define i32 @different_guards(
; GUARD: second:
; GUARD: %again = icmp ugt i32 %n, %length2
; GUARD-NEXT: br i1 %again, label %fail, label %exit
entry:
  br i1 %run, label %first, label %middle
first:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %bad = icmp ugt i32 %n, %length
  br i1 %bad, label %fail, label %middle
middle:
  call void @effect(i32 0)
  br i1 %retry, label %second, label %exit
second:
  %length2 = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %again = icmp ugt i32 %n, %length2
  br i1 %again, label %fail, label %exit
exit:
  ret i32 0
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %a)]
  ret i32 %r
}

; If the earlier comparison has an ordinary rejoining path on failure, it
; supplies no proof for the second check.
define i32 @rejoining_guard(ptr addrspace(1) noundef nonnull "java-klass"="101" %a, i32 noundef %n, i1 noundef %run) {
; GUARD-LABEL: define i32 @rejoining_guard(
; GUARD: second:
; GUARD: %again = icmp ugt i32 %n, %length
; GUARD-NEXT: br i1 %again, label %fail, label %exit
entry:
  br i1 %run, label %first, label %middle
first:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %bad = icmp ugt i32 %n, %length
  br i1 %bad, label %log, label %middle
log:
  call void @effect(i32 -1)
  br label %middle
middle:
  br i1 %run, label %second, label %exit
second:
  %length2 = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %again = icmp ugt i32 %n, %length2
  br i1 %again, label %fail, label %exit
exit:
  ret i32 0
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %a)]
  ret i32 %r
}
