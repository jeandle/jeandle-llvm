; RUN: opt -verify-each -jeandle-loop-strip-mining-iter=1000 -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s
; RUN: sed 's/1001/2000/' %s | opt -passes='loop-simplify,lcssa,safepoint-strip-mining' -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/1001/1002/' %s | opt -passes='loop-simplify,lcssa,safepoint-strip-mining' -S | FileCheck %s --check-prefix=KEEP
; RUN: sed '/^  %mul =/i\  store volatile i32 %%sum, ptr %out' %s | opt -passes='loop-simplify,lcssa,safepoint-strip-mining' -S | FileCheck %s --check-prefix=KEEP
; RUN: sed '/^  %mul =/i\  call void @leaf()' %s | opt -passes='loop-simplify,lcssa,safepoint-strip-mining' -S | FileCheck %s --check-prefix=KEEP
; RUN: sed '/^  %mul =/i\  %%div = sdiv i32 %%sum, %x' %s | opt -passes='loop-simplify,lcssa,safepoint-strip-mining' -S | FileCheck %s --check-prefix=KEEP
; RUN: sed '/^  call .*i32 23/d' %s | opt -passes='loop-simplify,lcssa,safepoint-strip-mining' -S | FileCheck %s --check-prefix=KEEP
; RUN: sed '/^  call .*i32 23/i\  br i1 %%skip, label %bypass, label %return\nbypass:\n  ret i32 0\nreturn:' %s | opt -passes='loop-simplify,lcssa,safepoint-strip-mining' -S | FileCheck %s --check-prefix=KEEP
; KEEP: call hotspotcc void @jeandle.safepoint_poll() #{{[0-9]+}} [ "deopt"(i32 19,

; Only a single non-repeating, non-throwing arithmetic tail may share a
; return poll. The full batch retains its own bound.
; CHECK-LABEL: @last(
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: %next = add nuw nsw i32 %iv, 1
; CHECK: icmp {{.*}}i32 %next, 1000
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll
; CHECK: xor i32 {{.*}}, 1000
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 23, i32 %[[R:[^ )]+]])
; CHECK-NEXT: ret i32 %[[R]]
; CHECK-NOT: call hotspotcc void @jeandle.safepoint_poll

declare void @leaf() nounwind "gc-leaf-function"
declare hotspotcc void @jeandle.safepoint_poll()
define i32 @last(i32 noundef %x, ptr %out, i1 %skip) "java-method" {
entry:
  br label %loop
loop:
  %iv = phi i32 [0, %entry], [%next, %loop]
  %sum = phi i32 [%x, %entry], [%v, %loop]
  %mul = mul i32 %sum, 31
  %v = xor i32 %mul, %iv
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 19, i32 %v, i32 %next) ]
  %done = icmp eq i32 %next, 1001
  br i1 %done, label %exit, label %loop
exit:
  %r = phi i32 [%v, %loop]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 23, i32 %r) ]
  ret i32 %r
}

!java-method-compilation = !{}
