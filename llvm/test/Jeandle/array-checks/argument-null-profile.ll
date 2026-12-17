; RUN: opt -passes='jeandle-check-preparation,simplifycfg,instcombine' -verify-each -S %s | FileCheck %s

declare i1 @jeandle.argument.null.profile(ptr addrspace(1), i1)
declare void @opaque(ptr addrspace(1))
declare void @state()
declare i32 @llvm.experimental.deoptimize.i32(...)

; Forwarding the argument and recording its deopt state do not consume its
; nullness. A legal null must reach the same call without going through deopt.
define i32 @forward(ptr addrspace(1) %arg) {
; CHECK-LABEL: define i32 @forward(
; CHECK-NEXT: entry:
; CHECK-NEXT: call void @opaque(ptr addrspace(1) %arg)
; CHECK-NEXT: ret i32 1
entry:
  %ok = call i1 @jeandle.argument.null.profile(ptr addrspace(1) %arg, i1 true)
  br i1 %ok, label %pass, label %fail
pass:
  call void @opaque(ptr addrspace(1) %arg)
  ret i32 1
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 1) ["deopt"(ptr addrspace(1) %arg)]
  ret i32 %r
}

define void @state_only(ptr addrspace(1) %arg) {
; CHECK-LABEL: define void @state_only(
; CHECK: %isnull = icmp eq ptr addrspace(1) %arg, null
; CHECK-NEXT: call void @state() [ "deopt"(i1 %isnull) ]
; CHECK-NEXT: ret void
entry:
  %ok = call i1 @jeandle.argument.null.profile(ptr addrspace(1) %arg, i1 true)
  br i1 %ok, label %pass, label %fail
pass:
  %isnull = icmp eq ptr addrspace(1) %arg, null
  call void @state() ["deopt"(i1 %isnull)]
  ret void
fail:
  unreachable
}

; A returned integer choice has no control flow to specialize. Its use by
; the return poll's frame state does not justify adding a guard either.
define i32 @choice(ptr addrspace(1) %arg) {
; CHECK-LABEL: define i32 @choice(
; CHECK: %isnull = icmp eq ptr addrspace(1) %arg, null
; CHECK-NEXT: %value = select i1 %isnull, i32 19, i32 23
; CHECK-NEXT: call void @state() [ "deopt"(i32 %value) ]
; CHECK-NEXT: ret i32 %value
entry:
  %ok = call i1 @jeandle.argument.null.profile(ptr addrspace(1) %arg, i1 true)
  br i1 %ok, label %pass, label %fail
pass:
  %isnull = icmp eq ptr addrspace(1) %arg, null
  %value = select i1 %isnull, i32 19, i32 23
  call void @state() ["deopt"(i32 %value)]
  ret i32 %value
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 2) ["deopt"(ptr addrspace(1) %arg)]
  ret i32 %r
}

; Specialization can still eliminate a conditional call.
define i32 @inlined(ptr addrspace(1) %arg) {
; CHECK-LABEL: define i32 @inlined(
; CHECK: icmp {{eq|ne}} ptr addrspace(1) %arg, null
; CHECK: br i1
; CHECK: call i32 (...) @llvm.experimental.deoptimize.i32
entry:
  %ok = call i1 @jeandle.argument.null.profile(ptr addrspace(1) %arg, i1 false)
  br i1 %ok, label %pass, label %fail
pass:
  %isnull = icmp eq ptr addrspace(1) %arg, null
  br i1 %isnull, label %null, label %notnull
null:
  ret i32 2
notnull:
  call void @opaque(ptr addrspace(1) %arg)
  ret i32 3
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 2) ["deopt"(ptr addrspace(1) %arg)]
  ret i32 %r
}

; Inlining can also replace the profiled argument by a constant.
define i1 @constant_arg(ptr addrspace(1) %other) {
; CHECK-LABEL: define i1 @constant_arg(
; CHECK-NEXT: entry:
; CHECK-NEXT: %test = icmp eq ptr addrspace(1) %other, null
; CHECK-NEXT: ret i1 %test
entry:
  %ok = call i1 @jeandle.argument.null.profile(ptr addrspace(1) null, i1 true)
  %test = icmp eq ptr addrspace(1) %other, null
  %result = and i1 %ok, %test
  ret i1 %result
}

!java-method-compilation = !{}

; Only the rarely taken arm of the inlined method consumes the comparison.
define i32 @cold_consumer(ptr addrspace(1) %arg, i1 %rare) {
; CHECK-LABEL: define i32 @cold_consumer(
; CHECK-NOT: deoptimize
; CHECK: icmp eq ptr addrspace(1) %arg, null
; CHECK-NOT: deoptimize
; CHECK: }
entry:
  %ok = call i1 @jeandle.argument.null.profile(ptr addrspace(1) %arg, i1 true)
  br i1 %ok, label %pass, label %fail
pass:
  br i1 %rare, label %cold, label %hot, !prof !0
cold:
  %isnull = icmp eq ptr addrspace(1) %arg, null
  call void @opaque(ptr addrspace(1) %arg)
  %v = select i1 %isnull, i32 2, i32 3
  ret i32 %v
hot:
  ret i32 4
fail:
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 2) ["deopt"(ptr addrspace(1) %arg)]
  ret i32 %r
}
!0 = !{!"branch_weights", i32 1, i32 10000}

; Encoding a boolean in a frame-state slot is not a program use.
define void @encoded_state(ptr addrspace(1) %arg) {
; CHECK-LABEL: define void @encoded_state(
; CHECK: %isnull = icmp eq ptr addrspace(1) %arg, null
; CHECK-NEXT: %slot = zext i1 %isnull to i32
; CHECK-NEXT: call void @state() [ "deopt"(i32 %slot) ]
; CHECK-NEXT: ret void
entry:
  %ok = call i1 @jeandle.argument.null.profile(ptr addrspace(1) %arg, i1 true)
  br i1 %ok, label %pass, label %fail
pass:
  %isnull = icmp eq ptr addrspace(1) %arg, null
  %slot = zext i1 %isnull to i32
  call void @state() ["deopt"(i32 %slot)]
  ret void
fail:
  unreachable
}
