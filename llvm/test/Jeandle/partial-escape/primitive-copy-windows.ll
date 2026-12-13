; RUN: opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/primitive-copy-windows.cblog %s | FileCheck %s --check-prefixes=CHECK,LE
; RUN: sed 's/e-p:64:64/E-p:64:64/' %s | opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg" -jeandle-vm-callback-log=%S/Inputs/primitive-copy-windows.cblog | FileCheck %s --check-prefixes=CHECK,BE

; RUN: sed 's/hotspotcc void @jeandle.unsafe_copy_memory/void @jeandle.unsafe_copy_memory/g' %s | opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform" -jeandle-vm-callback-log=%S/Inputs/primitive-copy-windows.cblog | FileCheck %s --check-prefix=ABI
; ABI-LABEL: define i32 @unsafe_overlap(
; ABI: call void @jeandle.unsafe_copy_memory

target datalayout = "e-p:64:64"
declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare void @jeandle.copy(ptr addrspace(1), i64, ptr addrspace(1), i64, i64, ptr, ptr, i64, i64)
declare hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1), i64, ptr addrspace(1), i64, i64, i1, i1)
declare void @guard_failure()
attributes #0 = { "jeandle.copy.kind"="arraycopy" "jeandle.copy.validated" }
attributes #1 = { "jeandle.copy.kind"="arraycopy" }
!java-method-compilation = !{}

; CHECK-LABEL: define void @publish(
; CHECK-NOT: call {{.*}}@jeandle.new_array
; CHECK: br i1 %guard
; CHECK: copy:
; CHECK: store atomic i32 %x, ptr addrspace(1) {{.*}} unordered, align 4
; CHECK: store atomic i32 0, ptr addrspace(1) {{.*}} unordered, align 4
; CHECK-NOT: call void @jeandle.copy
; CHECK: call void @guard_failure()
define void @publish(ptr addrspace(1) "java-klass"="12346" %dst, i32 %x, i1 %guard, i64 %dstlen) gc "hotspotgc" {
  %src = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 2, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %sp = getelementptr i8, ptr addrspace(1) %src, i64 16
  store i32 %x, ptr addrspace(1) %sp, align 4
  br i1 %guard, label %copy, label %fail
copy:
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dst, i64 1, i64 2, ptr null, ptr null, i64 2, i64 %dstlen) #0
  ret void
fail:
  call void @guard_failure()
  ret void
}

; The slow copy still checks a concrete destination's length and type.
; CHECK-LABEL: define void @unchecked(
; CHECK: call void @jeandle.copy
define void @unchecked(ptr addrspace(1) %dst, i64 %dstlen) gc "hotspotgc" {
  %src = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 2, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dst, i64 1, i64 2, ptr null, ptr null, i64 2, i64 %dstlen) #1
  ret void
}

; Move the three lowest-addressed bytes of a packed word one byte forward.
; Loading the complete destination verifies memmove snapshot order, preservation
; of the untouched byte and native-endian interpretation.
; CHECK-LABEL: define i32 @unsafe_overlap(
; CHECK-NOT: call
; LE: ret i32 857870609
; BE: ret i32 1145320226
define i32 @unsafe_overlap() gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i32 1144201745, ptr addrspace(1) %p, align 4
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 16, ptr addrspace(1) %a, i64 17, i64 3, i1 false, i1 false)
  %v = load i32, ptr addrspace(1) %p, align 4
  ret i32 %v
}

; CHECK-LABEL: define i32 @unsafe_cross_kind(
; CHECK-NOT: call
; CHECK: ret i32 %word
define i32 @unsafe_cross_kind(i32 %word) gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 8, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %b = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 17
  store i32 %word, ptr addrspace(1) %p, align 1
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 17, ptr addrspace(1) %b, i64 16, i64 4, i1 false, i1 false)
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  %v = load i32, ptr addrspace(1) %q, align 4
  ret i32 %v
}

; Native, header, and out-of-payload copies retain the protected operation.
; CHECK-LABEL: define void @unsafe_header(
; CHECK: call hotspotcc void @jeandle.unsafe_copy_memory
define void @unsafe_header() gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 4, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 15, ptr addrspace(1) %a, i64 17, i64 2, i1 false, i1 false)
  ret void
}

; CHECK-LABEL: define void @unsafe_oob(
; CHECK: call hotspotcc void @jeandle.unsafe_copy_memory
define void @unsafe_oob() gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 4, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 16, ptr addrspace(1) %a, i64 19, i64 2, i1 false, i1 false)
  ret void
}

; CHECK-LABEL: define void @unsafe_native(
; CHECK: call hotspotcc void @jeandle.unsafe_copy_memory
define void @unsafe_native(i64 %address) gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 4, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) null, i64 %address, ptr addrspace(1) %a, i64 16, i64 2, i1 true, i1 false)
  ret void
}

; Sub-element stores in an int[] cannot form native element groups. The
; original byte update and protected operation both survive materialization.
; CHECK-LABEL: define void @unsafe_fragment(
; CHECK: store i8 99
; CHECK: call hotspotcc void @jeandle.unsafe_copy_memory
define void @unsafe_fragment() gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 2, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 17
  store i8 99, ptr addrspace(1) %p, align 1
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 20, ptr addrspace(1) %a, i64 16, i64 2, i1 false, i1 false)
  ret void
}

; A late loss of eligibility revives the copy and its source initialization.
; Independent scalar stores to the real destination must not survive as well.
; CHECK-LABEL: define void @publish_rollback(
; CHECK: %src = call {{.*}}@jeandle.new_array
; CHECK-NOT: store
; CHECK: store i32 %x
; CHECK-NOT: store
; CHECK: call void @jeandle.copy
; CHECK-NOT: store
; CHECK: ret void
define void @publish_rollback(ptr addrspace(1) "java-klass"="12346" %dst, i32 %x, i64 %index) gc "hotspotgc" {
entry:
  %src = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 2, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %src, i64 16
  store i32 %x, ptr addrspace(1) %p, align 4
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dst, i64 0, i64 2, ptr null, ptr null, i64 2, i64 2) #0
  %c = icmp ne i64 %index, 0
  br i1 %c, label %derived, label %merge
derived:
  %ptr = getelementptr i8, ptr addrspace(1) %src, i64 %index
  br label %merge
merge:
  %address = phi ptr addrspace(1) [null, %entry], [%ptr, %derived]
  call void @consume_address(ptr addrspace(1) %address)
  ret void
}
declare void @consume_address(ptr addrspace(1))

; CHECK-LABEL: define void @unsafe_bundled(
; CHECK: call hotspotcc void @jeandle.unsafe_copy_memory{{.*}}"user.payload"
define void @unsafe_bundled() gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 4, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 16, ptr addrspace(1) %a, i64 17, i64 2, i1 false, i1 false) [ "user.payload"(i32 42) ]
  ret void
}

; Loading a real array from an ordinary compressed-oop field preserves its
; exact type through the heap-reference decode.
; CHECK-LABEL: define void @publish_to_field(
; CHECK-NOT: @jeandle.new_array
; CHECK: %dst = addrspacecast ptr addrspace(3) %field to ptr addrspace(1)
; CHECK: store atomic i32 19, ptr addrspace(1) {{.*}} unordered, align 4
; CHECK-NOT: @jeandle.copy
; CHECK: ret void
define void @publish_to_field(ptr addrspace(1) %holder) gc "hotspotgc" {
  %field = load atomic ptr addrspace(3), ptr addrspace(1) %holder unordered, align 4, !java-klass !0
  %dst = addrspacecast ptr addrspace(3) %field to ptr addrspace(1)
  %src = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %src, i64 16
  store i32 19, ptr addrspace(1) %p, align 4
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dst, i64 0, i64 1, ptr null, ptr null, i64 1, i64 4) #0
  ret void
}
!0 = !{i64 12346}

; A large fresh destination can be concrete and still thread private. A
; dynamic load observes the copied elements, without publishing the array.
; CHECK-LABEL: @private_destination(
; CHECK: %dst = call ptr addrspace(1) @jeandle.new_array
; CHECK-NOT: @jeandle.new_array
; CHECK-COUNT-8: store atomic i32 %x, ptr addrspace(1) {{.*}} unordered, align 4, !tbaa
; CHECK-NOT: store
; CHECK-NOT: @jeandle.copy
; CHECK: load atomic i32
define i32 @private_destination(i32 %x, i64 %i) gc "hotspotgc" {
  %dst = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 256, i32 1040, i32 16, i32 1048576, i1 false, i1 false)
  %src = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 8, i32 48, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %src, i64 16
  %p1 = getelementptr i8, ptr addrspace(1) %src, i64 20
  %p2 = getelementptr i8, ptr addrspace(1) %src, i64 24
  %p3 = getelementptr i8, ptr addrspace(1) %src, i64 28
  %p4 = getelementptr i8, ptr addrspace(1) %src, i64 32
  %p5 = getelementptr i8, ptr addrspace(1) %src, i64 36
  %p6 = getelementptr i8, ptr addrspace(1) %src, i64 40
  %p7 = getelementptr i8, ptr addrspace(1) %src, i64 44
  store i32 %x, ptr addrspace(1) %p
  store i32 %x, ptr addrspace(1) %p1
  store i32 %x, ptr addrspace(1) %p2
  store i32 %x, ptr addrspace(1) %p3
  store i32 %x, ptr addrspace(1) %p4
  store i32 %x, ptr addrspace(1) %p5
  store i32 %x, ptr addrspace(1) %p6
  store i32 %x, ptr addrspace(1) %p7
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dst, i64 0, i64 8, ptr null, ptr null, i64 8, i64 256) #0
  %q = getelementptr i32, ptr addrspace(1) %dst, i64 %i
  %r = load atomic i32, ptr addrspace(1) %q unordered, align 4
  ret i32 %r
}

; A fresh destination can also be shared through a derived pointer.
declare void @escape(ptr addrspace(1))
; CHECK-LABEL: @published_destination(
; CHECK: call void @escape
; CHECK: store atomic i32 %x, ptr addrspace(1) {{.*}} unordered, align 4
; CHECK-NOT: @jeandle.copy
; CHECK: ret void
define void @published_destination(i32 %x) gc "hotspotgc" {
  %dst = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 256, i32 1040, i32 16, i32 1048576, i1 false, i1 false)
  %addr = getelementptr i8, ptr addrspace(1) %dst, i64 20
  call void @escape(ptr addrspace(1) %addr)
  %src = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %src, i64 16
  store i32 %x, ptr addrspace(1) %p
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dst, i64 1, i64 1, ptr null, ptr null, i64 1, i64 256) #0
  ret void
}

; Atomicity of an unsafe transfer depends on both offsets and the byte count,
; independently of the primitive array element types.
; CHECK-LABEL: @unsafe_to_heap(
; CHECK-NOT: call
; CHECK: store atomic i64 %word, ptr addrspace(1) {{.*}} unordered, align 8
; CHECK-NOT: call
; CHECK: ret void
define void @unsafe_to_heap(ptr addrspace(1) nonnull "java-klass"="12345" %dst, i64 %word) gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 8, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i64 %word, ptr addrspace(1) %p, align 8
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 16, ptr addrspace(1) %dst, i64 24, i64 8, i1 false, i1 false)
  ret void
}

; CHECK-LABEL: @unsafe_from_heap(
; CHECK-NOT: call
; CHECK: [[WORD:%.*]] = load atomic i64, ptr addrspace(1) {{.*}} unordered, align 8
; CHECK-NOT: load
; CHECK-NOT: call
; LE: trunc i64 [[WORD]] to i8
; BE: lshr i64 [[WORD]], 56
; CHECK: ret i8
define i8 @unsafe_from_heap(ptr addrspace(1) nonnull "java-klass"="12345" %src) gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 8, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %src, i64 16, ptr addrspace(1) %a, i64 16, i64 8, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %v = load i8, ptr addrspace(1) %p
  ret i8 %v
}

; CHECK-LABEL: @unsafe_odd_offset(
; CHECK-NOT: call
; CHECK-COUNT-2: store atomic i8 {{.*}} unordered, align 1
; CHECK-NOT: call
; CHECK: ret void
define void @unsafe_odd_offset(ptr addrspace(1) nonnull "java-klass"="12345" %dst) gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 1, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 17, ptr addrspace(1) %dst, i64 16, i64 2, i1 false, i1 false)
  ret void
}

; CHECK-LABEL: @unsafe_unknown_type(
; CHECK: call hotspotcc void @jeandle.unsafe_copy_memory
define void @unsafe_unknown_type(ptr addrspace(1) nonnull %dst) gc "hotspotgc" {
  %a = call ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 4, i32 24, i32 16, i32 1048576, i1 false, i1 false)
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 16, ptr addrspace(1) %dst, i64 16, i64 4, i1 false, i1 false)
  ret void
}
