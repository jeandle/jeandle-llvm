; RUN: opt -passes=jeandle-late-check-optimization -debug-pass-manager -disable-output %s 2>&1 | FileCheck %s --implicit-check-not='Running analysis: ScalarEvolutionAnalysis'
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
