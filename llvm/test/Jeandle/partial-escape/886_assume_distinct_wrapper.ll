; RUN: opt -S -jeandle-trace-pea -jeandle-dump-pea-stats -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/886_assume_distinct_wrapper.cblog %s 2>&1 | FileCheck %s --check-prefixes=TRACE,CHECK

; jeandle.assume_java_type is transparent to the provable-distinctness proof
; behind an equality compare between a virtual object and a non-virtual
; operand: the proof peels the wrapper and decides on what it carries.
; Around a concrete parameter the wrapped value cannot denote the unpublished
; allocation, so the comparison folds to false and the object is eliminated.
; Around a value with no guaranteed definition the proof must fail: the
; wrapper could carry the object itself, so the comparison survives and the
; object materializes at it. The wrapper call itself never has a virtual
; operand here, so PEA leaves it in place in both functions.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1))

declare i32 @__gxx_personality_v0(...)

define i1 @distinctParam(ptr addrspace(1) %arg) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
         ptr inttoptr (i64 5555 to ptr), i32 16, i1 false)
      to label %n unwind label %u
n:
  %slot = getelementptr inbounds i8, ptr addrspace(1) %o, i64 8
  store atomic i32 7, ptr addrspace(1) %slot unordered, align 4
  %ext = call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %arg) #0
  %same = icmp eq ptr addrspace(1) %o, %ext
  ret i1 %same
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

define i1 @wrappedFreeze() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
         ptr inttoptr (i64 5555 to ptr), i32 16, i1 false)
      to label %n unwind label %u
n:
  %slot = getelementptr inbounds i8, ptr addrspace(1) %o, i64 8
  store atomic i32 7, ptr addrspace(1) %slot unordered, align 4
  %fr = freeze ptr addrspace(1) poison
  %ext = call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %fr) #0
  %same = icmp eq ptr addrspace(1) %o, %ext
  ret i1 %same
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

attributes #0 = { "java-klass"="5555" }

; TRACE: PEA: ReplaceLoad function=@distinctParam {{.*}}icmp eq ptr addrspace(1) %o, %ext
; TRACE: PEA stats @distinctParam: NeverEscapes=1 PartiallyEscapes=0 AlwaysEscapes=0
; TRACE-NOT: PEA: ReplaceLoad function=@wrappedFreeze {{.*}}icmp eq ptr
; TRACE: PEA: Materialize function=@wrappedFreeze [VO=0]
; TRACE: PEA stats @wrappedFreeze: NeverEscapes=0 PartiallyEscapes=1 AlwaysEscapes=0
; CHECK-LABEL: define i1 @distinctParam(
; CHECK-NOT: jeandle.new_instance
; CHECK-NOT: store atomic
; CHECK-NOT: poison
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %arg) #{{[0-9]+}}
; CHECK: ret i1 false

; CHECK-LABEL: define i1 @wrappedFreeze(
; CHECK: invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %fr) #{{[0-9]+}}
; CHECK: %same = icmp eq ptr addrspace(1) %o, %ext
; CHECK-NOT: poison
; CHECK: ret i1 %same

!java-method-compilation = !{}
