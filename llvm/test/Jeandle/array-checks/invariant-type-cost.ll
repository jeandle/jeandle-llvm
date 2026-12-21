; RUN: opt -passes=jeandle-invariant-type-checks -debug-pass-manager -disable-output %s 2>&1 | FileCheck %s --implicit-check-not='Running analysis: AssumptionAnalysis'
;
; Avoid building loop safety and assumption state when no invariant type
; predicate is present. A varying stored value cannot be checked on entry.
declare i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1)) nounwind "gc-leaf-function"
; CHECK: Running pass: InvariantTypeCheckOptimization on varying
define void @varying(ptr addrspace(1) noundef nonnull %array, ptr %src) {
entry:
  br label %loop
loop:
  %item = load volatile ptr addrspace(1), ptr %src
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) %item, ptr addrspace(1) %array)
  br i1 %ok, label %loop, label %exit
exit:
  ret void
}

!java-method-compilation = !{}
