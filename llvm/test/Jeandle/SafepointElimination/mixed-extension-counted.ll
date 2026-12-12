; RUN: opt -S -verify-each -passes='safepoint-poll-elimination,verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal %s | FileCheck %s
; RUN: opt -S -verify-each -passes='jeandle<O3>' -jeandle-vm-callback-log=%S/../Inputs/pre-pea-high-tier-e2e.cblog -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal %s | FileCheck %s --check-prefix=FINAL
; RUN: sed '/^  call hotspotcc void @jeandle.safepoint_poll/d' %s > %t
; RUN: not --crash opt -disable-output -passes='verify<jeandle-safepoint-coverage>' -jeandle-loop-strip-mining-iter=0 -jeandle-verify-safepoint-coverage=fatal %t 2>&1 | FileCheck %s --check-prefix=MISSING
; MISSING: in function 'zext_counted' has an uncovered backedge path

; For end = -1 every zero-extended value passes the latch comparison,
; including all 256 values of the repeating signed byte recurrence.
; CHECK-LABEL: @zext_counted(
; CHECK: call hotspotcc void @jeandle.safepoint_poll()
; CHECK: br i1 %more, label %loop
; FINAL-LABEL: @zext_counted(
; FINAL: store volatile i8
; FINAL: load volatile i64, ptr addrspace(2)
; FINAL: call {{.*}}@safepoint_handler{{.*}}"deopt"(i32 %next)
; FINAL: br i1 %more, label %loop
@llvm.used = appending global [2 x ptr] [ptr @jeandle.pre_barrier, ptr @jeandle.post_barrier], section "llvm.metadata"
define private hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %addr) #0 { ret void }
define private hotspotcc void @jeandle.post_barrier(ptr addrspace(1) %addr, ptr addrspace(1) %oop) #0 { ret void }
attributes #0 = { noinline "lower-phase"="1" }
declare hotspotcc void @safepoint_handler(ptr)
declare i64 @llvm.read_register.i64(metadata)
declare i32 @llvm.experimental.deoptimize.i32(...)
define private hotspotcc void @jeandle.safepoint_poll() #0 {
entry:
  %thread_reg = call i64 @llvm.read_register.i64(metadata !2)
  %pending = load volatile i64, ptr addrspace(2) inttoptr (i64 32 to ptr addrspace(2)), align 8, !jeandle.poll.word !3
  %bit = and i64 %pending, 1
  %needed = icmp ne i64 %bit, 0
  br i1 %needed, label %slow, label %exit
slow:
  %thread = inttoptr i64 %thread_reg to ptr
  call hotspotcc void @safepoint_handler(ptr %thread) [ "deopt"() ]
  br label %exit
exit:
  ret void
}
!2 = !{!"r15"}
!current-thread = !{!2}
!3 = !{i64 1}

define hotspotcc void @zext_counted(i64 noundef range(i64 -1, 128) %end, ptr %out) "java-method"="0" gc "hotspotgc" {
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %loop]
  store volatile i32 %i, ptr %out
  %dec = add i32 %i, -1
  %narrow = trunc i32 %dec to i8
  store volatile i32 %dec, ptr %out
  store volatile i8 %narrow, ptr %out
  %next = sext i8 %narrow to i32
  %checked = zext i32 %next to i64
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp sgt i64 %checked, %end
  br i1 %more, label %loop, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
