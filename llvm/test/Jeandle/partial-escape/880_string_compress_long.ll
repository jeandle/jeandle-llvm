; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/880_string_compress_long.cblog %s | FileCheck %s

; jeandle.string_compress over a virtual char[20] of constant Latin-1 chars
; into a virtual byte[20]. The conversion is bounded only by the
; virtualizable array length, like jeandle.copy over the same window: the
; call folds to its result (every char fits a byte, so the count is 20), the
; destination entries become the 20 compressed constants, the loads through
; the destination read them back, and both allocations disappear.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.string_compress(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1)

declare i32 @__gxx_personality_v0(...)

define i32 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %chars = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20002 to ptr), i32 20, i32 64, i32 16, i32 1048576, i1 false, i1 false)
      to label %nc unwind label %u
nc:
  %bytes = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 20, i32 48, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %c0 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 16
  store atomic i16 97, ptr addrspace(1) %c0 unordered, align 2
  %c1 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 18
  store atomic i16 98, ptr addrspace(1) %c1 unordered, align 2
  %c2 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 20
  store atomic i16 99, ptr addrspace(1) %c2 unordered, align 2
  %c3 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 22
  store atomic i16 100, ptr addrspace(1) %c3 unordered, align 2
  %c4 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 24
  store atomic i16 101, ptr addrspace(1) %c4 unordered, align 2
  %c5 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 26
  store atomic i16 102, ptr addrspace(1) %c5 unordered, align 2
  %c6 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 28
  store atomic i16 103, ptr addrspace(1) %c6 unordered, align 2
  %c7 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 30
  store atomic i16 104, ptr addrspace(1) %c7 unordered, align 2
  %c8 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 32
  store atomic i16 105, ptr addrspace(1) %c8 unordered, align 2
  %c9 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 34
  store atomic i16 106, ptr addrspace(1) %c9 unordered, align 2
  %c10 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 36
  store atomic i16 107, ptr addrspace(1) %c10 unordered, align 2
  %c11 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 38
  store atomic i16 108, ptr addrspace(1) %c11 unordered, align 2
  %c12 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 40
  store atomic i16 109, ptr addrspace(1) %c12 unordered, align 2
  %c13 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 42
  store atomic i16 110, ptr addrspace(1) %c13 unordered, align 2
  %c14 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 44
  store atomic i16 111, ptr addrspace(1) %c14 unordered, align 2
  %c15 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 46
  store atomic i16 112, ptr addrspace(1) %c15 unordered, align 2
  %c16 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 48
  store atomic i16 113, ptr addrspace(1) %c16 unordered, align 2
  %c17 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 50
  store atomic i16 114, ptr addrspace(1) %c17 unordered, align 2
  %c18 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 52
  store atomic i16 115, ptr addrspace(1) %c18 unordered, align 2
  %c19 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 54
  store atomic i16 116, ptr addrspace(1) %c19 unordered, align 2
  %r = call i32 @jeandle.string_compress(ptr addrspace(1) %chars, i32 0, ptr addrspace(1) %bytes, i32 0, i32 20, i1 false)
  %b0 = getelementptr inbounds i8, ptr addrspace(1) %bytes, i32 16
  %b19 = getelementptr inbounds i8, ptr addrspace(1) %bytes, i32 35
  %first = load atomic i8, ptr addrspace(1) %b0 unordered, align 1
  %last = load atomic i8, ptr addrspace(1) %b19 unordered, align 1
  %x = zext i8 %first to i32
  %y = zext i8 %last to i32
  %sum = add i32 %x, %y
  %answer = add i32 %sum, %r
  ret i32 %answer
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i32 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: call i32 @jeandle.string_compress
; CHECK-NOT: poison
; CHECK: ret i32 233

!java-method-compilation = !{}
