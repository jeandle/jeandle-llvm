; RUN: opt -S --jeandle -jeandle-pea-iterations=0 \
; RUN:   -jeandle-enable-inclusive-loop-versioning --print-pipeline-passes %s 2>&1 \
; RUN:   | FileCheck %s --implicit-check-not='safepoint-poll-elimination<cleanup>'
; RUN: opt -S --jeandle -jeandle-pea-iterations=0 \
; RUN:   -jeandle-enable-inclusive-loop-versioning=false \
; RUN:   --print-pipeline-passes %s 2>&1 \
; RUN:   | FileCheck %s --check-prefix=NO-INCLUSIVE \
; RUN:                    --implicit-check-not='safepoint-poll-elimination<cleanup>'
; RUN: opt -S --jeandle -jeandle-pea-iterations=0 -jeandle-loop-strip-mining-iter=0 \
; RUN:   --print-pipeline-passes %s 2>&1 \
; RUN:   | FileCheck %s --check-prefix=NO-STRIP \
; RUN:                    --implicit-check-not='safepoint-poll-elimination<cleanup>'
; RUN: opt -S -passes='jeandle<O0>' -jeandle-pea-iterations=0 -jeandle-loop-strip-mining-iter=0 \
; RUN:   --print-pipeline-passes %s 2>&1 \
; RUN:   | FileCheck %s --check-prefix=O0 \
; RUN:                    --implicit-check-not='safepoint-poll-elimination<cleanup>'

; The four-mode shape with Early repositioned to run AFTER the strip-mining
; canonicalization (SimplifyCFG, LoopSimplify/LCSSA, rotate/LICM), so it sees
; the most canonical loop form and no separate Cleanup pass is needed. The
; length of an array read from a field is moved out of the loop again after
; rotation and before IndVarSimplify, so the miners see one invariant limit.
; InclusiveLoopVersioning and StripMining run after Early. Loop-limit
; versioning precedes Early, and with strip mining off so does long
; counted-loop formation (so SCEV can bound int counted loops). At O3, LCSSA
; and atomic empty-loop deletion run after InsertGCBarriers.

; CHECK-NOT:  function(loop-simplify)
; CHECK-NOT:  function(lcssa)
; CHECK:      loop-mssa(licm<no-allowspeculation>,loop-rotate<header-duplication;no-prepare-for-lto>,licm<allowspeculation>))
; CHECK-SAME: function(jeandle-array-length-optimization),function(loop(indvars))
; CHECK-SAME: safepoint-loop-limit-versioning
; CHECK-SAME: safepoint-poll-elimination<early;defer-empty-loop-deletion>
; CHECK-SAME: safepoint-strip-mining<inclusive-loop-versioning;defer-empty-loop-deletion>
; CHECK-SAME: safepoint-strip-mining<strip-mining;defer-empty-loop-deletion>
; CHECK-SAME: safepoint-budget-strip-mining
; CHECK-SAME: safepoint-poll-elimination<after-strip-mining;defer-empty-loop-deletion>
; CHECK-SAME: insert-gc-barriers
; CHECK-SAME: function(lcssa)
; CHECK-SAME: safepoint-poll-elimination<loop-deletion-prep>
; CHECK-SAME: function(jeandle-check-optimization)
; CHECK-SAME: java-operation-lower<phase=1>
; CHECK-SAME: expand-narrow-oop-cast
; CHECK-SAME: function(jeandle-check-readiness)
; CHECK-SAME: function(lower-atomic-oops),verify-jeandle-oop-casts,rewrite-statepoints-for-gc
; CHECK-SAME: jeandle-narrow-oop-marker
; CHECK-SAME: java-operation-lower<phase=9>
; CHECK-SAME: java-operation-deletion
; CHECK-SAME: tls-pointer-rewrite
; NO-INCLUSIVE-NOT:  function(loop-simplify)
; NO-INCLUSIVE-NOT:  function(lcssa)
; NO-INCLUSIVE:      loop-mssa(licm<no-allowspeculation>,loop-rotate<header-duplication;no-prepare-for-lto>,licm<allowspeculation>))
; NO-INCLUSIVE-SAME: function(jeandle-array-length-optimization),function(loop(indvars))
; NO-INCLUSIVE-SAME: safepoint-loop-limit-versioning
; NO-INCLUSIVE-SAME: safepoint-poll-elimination<early;defer-empty-loop-deletion>
; NO-INCLUSIVE-NOT:  safepoint-strip-mining<inclusive-loop-versioning>
; NO-INCLUSIVE-SAME: safepoint-strip-mining<strip-mining;defer-empty-loop-deletion>
; NO-INCLUSIVE-SAME: safepoint-poll-elimination<after-strip-mining;defer-empty-loop-deletion>
; NO-INCLUSIVE-SAME: insert-gc-barriers
; NO-INCLUSIVE-SAME: function(lcssa)
; NO-INCLUSIVE-SAME: safepoint-poll-elimination<loop-deletion-prep>
; NO-INCLUSIVE-SAME: java-operation-lower<phase=1>
; NO-STRIP-NOT:  function(loop-simplify)
; NO-STRIP-NOT:  function(lcssa)
; NO-STRIP:      function(safepoint-loop-limit-versioning),function(jeandle-long-counted-loop),function(safepoint-poll-elimination<early;defer-empty-loop-deletion>)
; NO-STRIP-NOT:  function(simplifycfg
; NO-STRIP-NOT:  loop-mssa(
; NO-STRIP-NOT:  safepoint-strip-mining<inclusive-loop-versioning>
; NO-STRIP-NOT:  safepoint-strip-mining<strip-mining>
; NO-STRIP-SAME: insert-gc-barriers
; NO-STRIP-SAME: function(lcssa)
; NO-STRIP-SAME: safepoint-poll-elimination<loop-deletion-prep>
; NO-STRIP-SAME: java-operation-lower<phase=1>
; O0-NOT: function(loop-simplify)
; O0-NOT: function(lcssa)
; O0: function(safepoint-loop-limit-versioning),function(jeandle-long-counted-loop),function(safepoint-poll-elimination<early>)
; O0-NOT: loop-mssa(
; O0-NOT: safepoint-strip-mining<inclusive-loop-versioning>
; O0-NOT: safepoint-strip-mining<strip-mining>
; O0-SAME: insert-gc-barriers
; O0-NOT: function(lcssa)
; O0-NOT: safepoint-poll-elimination<loop-deletion-prep>
; O0-SAME: java-operation-lower<phase=1>

define hotspotcc void @f() {
entry:
  ret void
}
