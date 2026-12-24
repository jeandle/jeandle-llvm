; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/866_arraystorecheck_guard_mismatch.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; A value statically typed 6666 (Double) passes a jeandle.check_instanceof
; guard for its own klass before an aastore into a virtual Number[] (element
; klass 4444). 6666 is not a Number, so the store check must survive and
; the array materializes at it (a failed guard never elides the check). The
; stats pin that PEA analyzed the allocation and classified it as partially
; escaping instead of eliding the check.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1))

declare i32 @__gxx_personality_v0(...)

define i1 @test(ptr addrspace(1) "java-klass"="6666" %v) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %arr = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
           ptr inttoptr (i64 8888 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
        to label %n unwind label %u
n:
  %c = call hotspotcc i1 @jeandle.check_instanceof(ptr inttoptr (i64 6666 to ptr), ptr addrspace(1) %v)
  br i1 %c, label %ok, label %out
ok:
  %r = call hotspotcc i1 @jeandle.array_store_check(ptr addrspace(1) %v, ptr addrspace(1) %arr)
  ret i1 %r
out:
  ret i1 false
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; TRACE: PEA stats @test: NeverEscapes=0 PartiallyEscapes=1 AlwaysEscapes=0
; CHECK-LABEL: define i1 @test
; CHECK: jeandle.new_array
; CHECK: call hotspotcc i1 @jeandle.array_store_check
; CHECK-NOT: poison
; CHECK: ret i1 %r

!java-method-compilation = !{}
