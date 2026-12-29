; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/875_arraystorecheck_guard_failed_edge.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; The store check sits on the edge where the jeandle.check_instanceof guard
; for klass 5555 failed: there the value's type is only known to exclude
; 5555, nothing proves it assignable to the element klass, and the check
; must survive on the materialized array. The stats pin that PEA analyzed
; the allocation and classified it as partially escaping instead of eliding
; the check.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1))

declare i32 @__gxx_personality_v0(...)

define i1 @test(ptr addrspace(1) %v) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %arr = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
           ptr inttoptr (i64 8888 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
        to label %n unwind label %u
n:
  %c = call hotspotcc i1 @jeandle.check_instanceof(ptr inttoptr (i64 5555 to ptr), ptr addrspace(1) %v)
  br i1 %c, label %ok, label %out
ok:
  ret i1 true
out:
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %arr)
  ret i1 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE: PEA stats @test: NeverEscapes=0 PartiallyEscapes=1 AlwaysEscapes=0
; CHECK-LABEL: define i1 @test
; CHECK-NOT: poison
; CHECK: jeandle.new_array
; CHECK-DAG: call hotspotcc i1 @jeandle.array_store_check
; CHECK-DAG: ret i1 %{{.+}}

!java-method-compilation = !{}
