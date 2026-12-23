; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/879_string_equals_long_arrays.cblog %s | FileCheck %s

; jeandle.string_equals over two virtual byte[20]: every compared cell is a
; constant or the Java default, so the result is decided cell by cell like
; jeandle.memcmp over the same arrays. The compared length is bounded only by
; the virtualizable array length, not by a separate scalar limit: equal
; contents fold to 1, a differing last cell folds to 0, and both pairs of
; allocations disappear.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.string_equals(ptr addrspace(1), ptr addrspace(1), i32)

declare i32 @__gxx_personality_v0(...)

define i32 @equal20() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 20, i32 48, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 7, ptr addrspace(1) %a0 unordered, align 1
  %a19 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 35
  store atomic i8 9, ptr addrspace(1) %a19 unordered, align 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 20, i32 48, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  store atomic i8 7, ptr addrspace(1) %b0 unordered, align 1
  %b19 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 35
  store atomic i8 9, ptr addrspace(1) %b19 unordered, align 1
  %r = call i32 @jeandle.string_equals(ptr addrspace(1) %a, ptr addrspace(1) %b, i32 20)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

define i32 @differLast20() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 20, i32 48, i32 16, i32 1048576, i1 false, i1 false)
      to label %na unwind label %u
na:
  %a0 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 16
  store atomic i8 7, ptr addrspace(1) %a0 unordered, align 1
  %a19 = getelementptr inbounds i8, ptr addrspace(1) %a, i32 35
  store atomic i8 9, ptr addrspace(1) %a19 unordered, align 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 20, i32 48, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 16
  store atomic i8 7, ptr addrspace(1) %b0 unordered, align 1
  %b19 = getelementptr inbounds i8, ptr addrspace(1) %b, i32 35
  store atomic i8 8, ptr addrspace(1) %b19 unordered, align 1
  %r = call i32 @jeandle.string_equals(ptr addrspace(1) %a, ptr addrspace(1) %b, i32 20)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i32 @equal20
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: call i32 @jeandle.string_equals
; CHECK-NOT: poison
; CHECK: ret i32 1

; CHECK-LABEL: define i32 @differLast20
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: call i32 @jeandle.string_equals
; CHECK-NOT: poison
; CHECK: ret i32 0

!java-method-compilation = !{}
