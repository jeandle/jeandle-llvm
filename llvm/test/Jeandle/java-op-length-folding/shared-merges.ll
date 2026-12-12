; RUN: %python %S/Inputs/shared-merges.py > %t.ll
; RUN: opt -S -passes=java-op-length-folding -verify-each %t.ll | FileCheck %s
;
; The root PHI counts as one level. Both queries should use the same
; projection, whichever incoming edge first exposes the common suffix.
; CHECK-LABEL: @forward31(
; CHECK-COUNT-31: select i1 %cond, i32
; CHECK-NOT: select i1 %cond, i32
; CHECK: %[[LEN:.*]] = phi i32
; CHECK-NOT: @jeandle.arraylength
; CHECK: add i32 %[[LEN]], %[[LEN]]
; CHECK-LABEL: @reverse31(
; CHECK-COUNT-31: select i1 %cond, i32
; CHECK-NOT: select i1 %cond, i32
; CHECK: %[[LEN:.*]] = phi i32
; CHECK-NOT: @jeandle.arraylength
; CHECK: add i32 %[[LEN]], %[[LEN]]

; CHECK-LABEL: @forward32(
; CHECK-NOT: allocation.property
; CHECK-COUNT-2: call hotspotcc i32 @jeandle.arraylength
; CHECK-LABEL: @reverse32(
; CHECK-NOT: allocation.property
; CHECK-COUNT-2: call hotspotcc i32 @jeandle.arraylength
; CHECK-LABEL: @forward64(
; CHECK-NOT: allocation.property
; CHECK-COUNT-2: call hotspotcc i32 @jeandle.arraylength
; CHECK-LABEL: @reverse64(
; CHECK-NOT: allocation.property
; CHECK-COUNT-2: call hotspotcc i32 @jeandle.arraylength

; CHECK-LABEL: @wide_nodes(
; CHECK-NOT: allocation.property
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK-LABEL: @wide_edges(
; CHECK-NOT: allocation.property
; CHECK: call hotspotcc i32 @jeandle.arraylength
