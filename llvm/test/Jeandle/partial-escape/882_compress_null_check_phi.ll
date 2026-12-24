; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-pea-iterations=1 -jeandle-vm-callback-log=%S/Inputs/882_compress_null_check_phi.cblog %s | FileCheck %s

; The inlined String(char[]) constructor wraps the compressing helper: its
; result is compared against the length with an integer icmp and a branch,
; and the byte[] or null reaches the constructor's null check through a PHI.
; Within a single PEA round the compress call folds to the length, the icmp
; resolves through that scalar alias, the branch's other edge is dead, the
; PHI carries the virtual byte[] alone, and the null check folds — so the
; jeandle.string_equals that follows sees two virtual payloads and folds.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.string_compress(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1)
declare i32 @jeandle.string_equals(ptr addrspace(1), ptr addrspace(1), i32)

declare i32 @__gxx_personality_v0(...)

define i32 @test() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %chars = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20002 to ptr), i32 2, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nc unwind label %u
nc:
  %c0 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 16
  store atomic i16 97, ptr addrspace(1) %c0 unordered, align 2
  %c1 = getelementptr inbounds i8, ptr addrspace(1) %chars, i32 18
  store atomic i16 98, ptr addrspace(1) %c1 unordered, align 2
  %bytes = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
         ptr inttoptr (i64 20001 to ptr), i32 2, i32 32, i32 16, i32 1048576, i1 false, i1 false)
      to label %nb unwind label %u
nb:
  %r = call i32 @jeandle.string_compress(ptr addrspace(1) %chars, i32 0, ptr addrspace(1) %bytes, i32 0, i32 2, i1 false)
  %fits = icmp eq i32 %r, 2
  br i1 %fits, label %compressed, label %not_compressed
compressed:
  br label %ctor
not_compressed:
  br label %ctor
ctor:
  %value = phi ptr addrspace(1) [ %bytes, %compressed ], [ null, %not_compressed ]
  %is_null = icmp eq ptr addrspace(1) %value, null
  br i1 %is_null, label %utf16, label %latin1
utf16:
  ret i32 -1
latin1:
  %eq = call i32 @jeandle.string_equals(ptr addrspace(1) %value, ptr addrspace(1) %bytes, i32 2)
  ret i32 %eq
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i32 @test
; CHECK-NOT: jeandle.new_array
; CHECK-NOT: call i32 @jeandle.string_compress
; CHECK-NOT: call i32 @jeandle.string_equals
; CHECK-NOT: poison
; CHECK: ret i32 1

!java-method-compilation = !{}
