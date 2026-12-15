; RUN: opt -passes=jeandle-late-check-optimization -debug-pass-manager -disable-output %s 2>&1 | FileCheck %s --implicit-check-not='Running analysis: ScalarEvolutionAnalysis'
; RUN: sed 's/ !prof !0//' %s | opt -passes=jeandle-late-check-optimization -debug-pass-manager -disable-output 2>&1 | FileCheck %s --check-prefix=UNPROFILED
;
; An unchecked loop with only a direct latch comparison does not need another
; loop-check pipeline after poll removal. Its entry protection remains.

; CHECK: Running pass: CheckOptimization on invariant_length
declare noundef range(i32 0, -2147483648) i32 @jeandle.arraylength(ptr addrspace(1) noundef nonnull) nounwind willreturn memory(read)
declare i32 @llvm.experimental.deoptimize.i32(...)

define i32 @invariant_length(ptr addrspace(1) noundef nonnull %array, i32 %n) {
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %safe = icmp ule i32 %n, %length
  br i1 %safe, label %start, label %fail
start:
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %start ], [ %next, %body ]
  %sum = phi i32 [ 0, %start ], [ %added, %body ]
  br label %body
body:
  %address = getelementptr i32, ptr addrspace(1) %array, i32 %i
  %v = load i32, ptr addrspace(1) %address
  %added = add i32 %sum, %v
  %next = add nuw nsw i32 %i, 1
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  %result = phi i32 [ 0, %start ], [ %added, %body ]
  ret i32 %result
fail:
  %deopt = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -26) ["deopt"(ptr addrspace(1) %array)]
  ret i32 %deopt
}

!java-method-compilation = !{}

; Strip mining adds a header exit, bound arithmetic and an outer poll to
; an otherwise unchecked loop. None of them needs a new range proof.
; CHECK: Running pass: CheckOptimization on bounded_batch
; Without an entry profile, retain the rotation and IV simplification that
; expose a countable inner loop to the unroller.
; UNPROFILED: Running pass: CheckOptimization on bounded_batch
; UNPROFILED: Running analysis: ScalarEvolutionAnalysis on bounded_batch
declare void @jeandle.safepoint_poll()
define i32 @bounded_batch(ptr addrspace(1) noundef nonnull %array) !prof !0 {
entry:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  br label %outer
outer:
  %base = phi i32 [0, %entry], [%next, %poll]
  %sum = phi i32 [0, %entry], [%added, %poll]
  %enter = icmp slt i32 %base, %length
  br i1 %enter, label %pre, label %exit
pre:
  %distance = sub i32 %length, %base
  %remaining = call i32 @llvm.smax.i32(i32 %distance, i32 0)
  %batch = call i32 @llvm.smin.i32(i32 %remaining, i32 1000)
  %limit = add i32 %base, %batch
  br label %inner
inner:
  %i = phi i32 [%base, %pre], [%next, %inner]
  %s = phi i32 [%sum, %pre], [%added, %inner]
  %p = getelementptr i32, ptr addrspace(1) %array, i32 %i
  %v = load i32, ptr addrspace(1) %p
  %added = add i32 %s, %v
  %next = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %inner, label %poll
poll:
  call void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"(i32 %next) ]
  br label %outer
exit:
  ret i32 %sum
}

!0 = !{!"function_entry_count", i64 100}

; A dedicated poll on the backedge makes the batch decision the latch's
; sole predecessor instead of the latch itself. This is still loop control.
; RUN: sed 's/icmp slt i32 %next, %n$/icmp slt i32 %next, 1024/' %s | opt -passes=jeandle-late-check-optimization -debug-pass-manager -disable-output 2>&1 | FileCheck %s --check-prefix=CONSTANT
; CONSTANT: Running pass: CheckOptimization on trailing_poll
; CONSTANT: Running analysis: ScalarEvolutionAnalysis on trailing_poll
; CHECK: Running pass: CheckOptimization on trailing_poll
; UNPROFILED: Running pass: CheckOptimization on trailing_poll
; UNPROFILED: Running analysis: ScalarEvolutionAnalysis on trailing_poll
define i32 @trailing_poll(ptr addrspace(1) noundef nonnull %array, i32 noundef %n) !prof !0 {
entry:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %outer, label %end
outer:
  %base = phi i32 [0, %entry], [%next, %poll]
  %sum = phi i32 [0, %entry], [%added, %poll]
  %distance = sub i32 %n, %base
  %batch = call i32 @llvm.smin.i32(i32 %distance, i32 1000)
  %limit = add i32 %base, %batch
  br label %inner
inner:
  %i = phi i32 [%base, %outer], [%next, %inner]
  %s = phi i32 [%sum, %outer], [%added, %inner]
  %p = getelementptr i32, ptr addrspace(1) %array, i32 %i
  %v = load i32, ptr addrspace(1) %p
  %added = add i32 %s, %v
  %next = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %next, %limit
  br i1 %more, label %inner, label %check
check:
  %again = icmp slt i32 %next, %n
  br i1 %again, label %poll, label %end
poll:
  call void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" [ "deopt"(i32 %next) ]
  br label %outer
end:
  %result = phi i32 [0, %entry], [%added, %check]
  ret i32 %result
}
