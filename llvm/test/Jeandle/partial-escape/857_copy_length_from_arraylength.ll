; RUN: opt -S -jeandle-pea-iterations=1 -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/857_copy_length_from_arraylength.cblog %s | FileCheck %s

; Both ends of an arraycopy are virtual byte[4]. The length operand is the
; source's jeandle.arraylength result widened to i64; PEA folds arraylength
; to the allocation's constant length in the same block, and the copy must
; consume that scalar alias without waiting for a later canonicalization.
; The single PEA round rules out a later round: the copy folds in the round
; that resolved its length.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))
declare void @jeandle.copy(ptr addrspace(1), i64, ptr addrspace(1), i64, i64, ptr, ptr, i64, i64)

declare i32 @__gxx_personality_v0(...)

define i8 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %src = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
            ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
         to label %n1 unwind label %u
n1:
  %dst = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
            ptr inttoptr (i64 20001 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
         to label %n2 unwind label %u
n2:
  %s0 = getelementptr inbounds i8, ptr addrspace(1) %src, i32 16
  %s1 = getelementptr inbounds i8, ptr addrspace(1) %src, i32 17
  %s2 = getelementptr inbounds i8, ptr addrspace(1) %src, i32 18
  %s3 = getelementptr inbounds i8, ptr addrspace(1) %src, i32 19
  store atomic i8 1, ptr addrspace(1) %s0 unordered, align 1
  store atomic i8 2, ptr addrspace(1) %s1 unordered, align 1
  store atomic i8 3, ptr addrspace(1) %s2 unordered, align 1
  store atomic i8 4, ptr addrspace(1) %s3 unordered, align 1
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %src)
  %len64 = zext i32 %len to i64
  invoke void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dst, i64 0, i64 %len64,
                            ptr inttoptr (i64 20001 to ptr), ptr inttoptr (i64 20001 to ptr), i64 %len64, i64 %len64)
      #0 to label %n3 unwind label %u
n3:
  %d2 = getelementptr inbounds i8, ptr addrspace(1) %dst, i32 18
  %v = load atomic i8, ptr addrspace(1) %d2 unordered, align 1
  ret i8 %v
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

attributes #0 = { "jeandle.copy.kind"="arraycopy" }

; CHECK-LABEL: define i8 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: jeandle.copy
; CHECK-NOT: jeandle.arraylength
; CHECK-NOT: poison
; CHECK: ret i8 3

!java-method-compilation = !{}
