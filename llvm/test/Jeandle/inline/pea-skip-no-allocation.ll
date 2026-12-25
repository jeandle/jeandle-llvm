; RUN: opt -S -verify-each -stats -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/javaop-lowering-in-driver.cblog %S/javaop-lowering-in-driver.ll 2>&1 | FileCheck %s --check-prefix=CHECK --check-prefix=STATS

; A root with a Java call but no allocation. The inline driver still inlines
; and lowers, but the PEA refinement step has nothing to virtualize (and no
; allocation could enable an inline), so it is never entered and no driver
; statistic is reported.

; CHECK-LABEL: define hotspotcc i32 @root(
; CHECK-NOT: @jeandle.example_op
; CHECK-NOT: define available_externally

; STATS: Statistics Collected
; STATS-NOT: jeandle-inline-driver -
