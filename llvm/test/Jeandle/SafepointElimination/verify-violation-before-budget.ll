; RUN: not --crash opt -passes='verify<jeandle-safepoint-coverage>' -jeandle-verify-safepoint-coverage=fatal -jeandle-safepoint-max-depth=1 -disable-output %s 2>&1 | FileCheck %s --check-prefix=PRIOR
; PRIOR: loop with header 'outer' in function 'bad_outer' has an uncovered backedge path
; PRIOR: coverage not verified for 'bad_outer': analysis budget exhausted
; PRIOR: Jeandle safepoint coverage verification failed

; A depth limit reached after diagnosing the parent cannot cancel that result.
define void @bad_outer(ptr %flag) "java-method" {
entry:
  br label %outer
outer:
  %bypass = load volatile i1, ptr %flag
  br i1 %bypass, label %outer, label %inner
inner:
  %repeat = load volatile i1, ptr %flag
  br i1 %repeat, label %inner, label %outer
}
