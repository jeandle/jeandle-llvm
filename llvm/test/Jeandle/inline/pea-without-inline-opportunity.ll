; RUN: opt -S -passes=jeandle-inline-driver -jeandle-inline-pea=converged -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-without-inline-opportunity.cblog %s 2>&1 | FileCheck %s --implicit-check-not='INLINE-PEA begin'
; RUN: opt -S -passes='jeandle-inline-driver,function(partial-escape-iterative)' -jeandle-inline-pea=converged -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-without-inline-opportunity.cblog %s 2>&1 | FileCheck %s --check-prefix=LATE --implicit-check-not='INLINE-PEA begin'

; An allocation alone does not justify inline feedback. Keep it for the late
; PEA phase when there is no Java invocation that could expose another inline.
; The second pipeline checks that skipping early PEA preserves scalar replacement.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare i32 @__gxx_personality_v0(...)

define hotspotcc i32 @root(i32 %value) #0 gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %object = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false)
          to label %body unwind label %unwind
body:
  %field = getelementptr inbounds i8, ptr addrspace(1) %object, i64 8
  store atomic i32 %value, ptr addrspace(1) %field unordered, align 4
  %loaded = load atomic i32, ptr addrspace(1) %field unordered, align 4
  ret i32 %loaded
unwind:
  %exception = landingpad i64 cleanup
  resume i64 %exception
}

attributes #0 = { "java-method"="1" }
!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!0 = !{i32 5}

; CHECK-LABEL: define hotspotcc i32 @root(
; CHECK: invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: store atomic i32 %value
; CHECK: %loaded = load atomic i32
; CHECK: ret i32 %loaded

; LATE-LABEL: define hotspotcc i32 @root(
; LATE-NEXT: entry:
; LATE-NEXT: ret i32 %value
