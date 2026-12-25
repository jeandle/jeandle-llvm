; RUN: opt -S -verify-each -stats -jeandle-inline-pea-rounds=0 -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/pea-devirt.cblog %S/pea-devirt.ll 2>&1 | FileCheck %s --check-prefix=DISABLED --check-prefix=STATS
; RUN: opt -S -verify-each -stats -jeandle-pea=false -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/pea-devirt.cblog %S/pea-devirt.ll 2>&1 | FileCheck %s --check-prefix=DISABLED --check-prefix=STATS
; RUN: opt -S -verify-each -stats -jeandle-pea-iterations=0 -passes=jeandle-inline-driver -jeandle-vm-callback-log=%S/Inputs/pea-devirt.cblog %S/pea-devirt.ll 2>&1 | FileCheck %s --check-prefix=DISABLED --check-prefix=STATS

; The pea-devirt.ll root, with the driver's PEA refinement step switched off
; in each of the three ways: a zero round budget, the PEA master switch, and a
; zero PEA iteration count. In every case the interface call stays virtual and
; both allocations survive, exactly as before the refinement step existed.

; DISABLED-LABEL: define hotspotcc i32 @root(
; DISABLED-COUNT-2: invoke {{.*}}@jeandle.new_instance
; DISABLED: invoke {{.*}}@Op_apply

; STATS: Statistics Collected
; STATS-NOT: jeandle-inline-driver -
