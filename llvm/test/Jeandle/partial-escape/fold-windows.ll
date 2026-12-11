; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/primitive-copy-windows.cblog %s | FileCheck %s --check-prefixes=FOLD
; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/primitive-copy-windows.cblog -jeandle-pea-max-array-length=16 %s | FileCheck %s --check-prefixes=KEEP

; Fold windows are bounded by the virtual arrays that hold them. An array
; beyond the virtualization cap is not a fold candidate at all.

target datalayout = "e-p:64:64"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)
declare void @jeandle.copy(ptr addrspace(1), i64, ptr addrspace(1), i64, i64, ptr, ptr, i64, i64)
declare hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1), i64, ptr addrspace(1), i64, i64, i1, i1)
attributes #0 = { "jeandle.copy.kind"="arraycopy" "jeandle.copy.validated" }
!java-method-compilation = !{}

; Two virtual arrays, 33 bytes. Only the last byte of the window differs, so
; a compare that stops before the end reports equality.
; FOLD-LABEL: define i32 @wide_virtual_pair(
; FOLD-NOT: @jeandle.new_array
; FOLD-NOT: @jeandle.memcmp(
; FOLD-NOT: load
; FOLD: ret i32 1
; KEEP-LABEL: define i32 @wide_virtual_pair(
; KEEP: @jeandle.new_array
; KEEP: call hotspotcc i32 @jeandle.memcmp(
define i32 @wide_virtual_pair(i8 %x) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 40, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 40, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  %pe = getelementptr i8, ptr addrspace(1) %a, i64 48
  %qe = getelementptr i8, ptr addrspace(1) %b, i64 48
  store i8 %x, ptr addrspace(1) %p
  store i8 %x, ptr addrspace(1) %q
  store i8 1, ptr addrspace(1) %pe
  store i8 2, ptr addrspace(1) %qe
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 33)
  ret i32 %r
}

; 33 bytes against a concrete operand: whole words from the start of the
; window, then a last word starting at 25. No other byte is read.
; FOLD-LABEL: define i32 @wide_concrete_pair(
; FOLD-NOT: @jeandle.new_array
; FOLD-NOT: @jeandle.memcmp(
; FOLD-COUNT-4: load i64, ptr addrspace(1)
; FOLD-NOT: load
; FOLD: {{[^0-9]}}i64 25{{(,|$)}}
; FOLD: load i64, ptr addrspace(1)
; FOLD-NOT: load
; FOLD: ret i32 %
; KEEP-LABEL: define i32 @wide_concrete_pair(
; KEEP: @jeandle.new_array
; KEEP: call hotspotcc i32 @jeandle.memcmp(
define i32 @wide_concrete_pair(ptr addrspace(1) %real, i8 %x) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 40, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i8 %x, ptr addrspace(1) %p
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 33)
  ret i32 %r
}

; 24 bytes against a concrete operand, a whole number of words: three loads
; and no tail word.
; FOLD-LABEL: define i32 @wide_concrete_words(
; FOLD-NOT: @jeandle.new_array
; FOLD-NOT: @jeandle.memcmp(
; FOLD-COUNT-3: load i64, ptr addrspace(1)
; FOLD-NOT: load
; FOLD: ret i32 %
; KEEP-LABEL: define i32 @wide_concrete_words(
; KEEP: @jeandle.new_array
; KEEP: call hotspotcc i32 @jeandle.memcmp(
define i32 @wide_concrete_words(ptr addrspace(1) %real, i8 %x) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 40, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i8 %x, ptr addrspace(1) %p
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 24)
  ret i32 %r
}

; A constant length that does not fit an unsigned byte count is left to the
; call: no low part of it may stand for the window.
; FOLD-LABEL: define i32 @oversized_length(
; FOLD: @jeandle.new_array
; FOLD: call hotspotcc i32 @jeandle.memcmp(
; KEEP-LABEL: define i32 @oversized_length(
; KEEP: @jeandle.new_array
; KEEP: call hotspotcc i32 @jeandle.memcmp(
define i32 @oversized_length(ptr addrspace(1) %real, i8 %x) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 40, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i8 %x, ptr addrspace(1) %p
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 4294967312)
  ret i32 %r
}

; Each of the 24 elements becomes one store into the concrete destination,
; from its first element to its last, and nothing else is written.
; FOLD-LABEL: define void @wide_copy(
; FOLD-NOT: @jeandle.new_array
; FOLD-NOT: store
; FOLD: getelementptr {{.*}} ptr addrspace(1) %dst, i64 16
; FOLD: store atomic i32 %x, ptr addrspace(1) {{.*}} unordered, align 4
; FOLD-COUNT-22: store atomic i32 0, ptr addrspace(1) {{.*}} unordered, align 4
; FOLD: getelementptr {{.*}} ptr addrspace(1) %dst, i64 108
; FOLD: store atomic i32 0, ptr addrspace(1) {{.*}} unordered, align 4
; FOLD-NOT: store
; FOLD-NOT: call void @jeandle.copy
; FOLD: ret void
; KEEP-LABEL: define void @wide_copy(
; KEEP: @jeandle.new_array
; KEEP: call void @jeandle.copy
define void @wide_copy(ptr addrspace(1) "java-klass"="12346" %dst, i32 %x) gc "hotspotgc" {
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12346 to ptr), i32 24, i32 112, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %src, i64 16
  store i32 %x, ptr addrspace(1) %p, align 4
  call void @jeandle.copy(ptr addrspace(1) %src, i64 0, ptr addrspace(1) %dst, i64 0, i64 24, ptr null, ptr null, i64 24, i64 24) #0
  ret void
}

; 48 bytes between two virtual arrays. The first and the last byte of the
; window arrive, and the first byte after the window keeps its default: the
; result is 7 + 10 * 9 + 100 * 0.
; FOLD-LABEL: define i32 @wide_unsafe_copy(
; FOLD-NOT: @jeandle.new_array
; FOLD-NOT: call hotspotcc void @jeandle.unsafe_copy_memory
; FOLD-NOT: load
; FOLD-NOT: store
; FOLD: ret i32 97
; KEEP-LABEL: define i32 @wide_unsafe_copy(
; KEEP: @jeandle.new_array
; KEEP: call hotspotcc void @jeandle.unsafe_copy_memory
define i32 @wide_unsafe_copy() gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 64, i32 80, i32 16, i32 1048576, i1 false, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 64, i32 80, i32 16, i32 1048576, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %e = getelementptr i8, ptr addrspace(1) %a, i64 63
  %s = getelementptr i8, ptr addrspace(1) %a, i64 64
  store i8 7, ptr addrspace(1) %p
  store i8 9, ptr addrspace(1) %e
  store i8 5, ptr addrspace(1) %s
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %a, i64 16, ptr addrspace(1) %b, i64 16, i64 48, i1 false, i1 false)
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  %t = getelementptr i8, ptr addrspace(1) %b, i64 63
  %u = getelementptr i8, ptr addrspace(1) %b, i64 64
  %v = load i8, ptr addrspace(1) %q
  %w = load i8, ptr addrspace(1) %t
  %y = load i8, ptr addrspace(1) %u
  %zv = zext i8 %v to i32
  %zw = zext i8 %w to i32
  %zy = zext i8 %y to i32
  %zw10 = mul i32 %zw, 10
  %zy100 = mul i32 %zy, 100
  %z1 = add i32 %zv, %zw10
  %z = add i32 %z1, %zy100
  ret i32 %z
}

; A dense misaligned copy of 1016 bytes between two virtual long[128] arrays.
; Every element of the source carries a value of its own, and both windows
; start 4 bytes off the element alignment, inside the payload of both
; arrays. No element lies outside the window: element 0 keeps its 4 low
; bytes and receives its 4 high bytes, element 127 receives its 4 low bytes
; and keeps its 4 high bytes, and the 126 elements between are copied
; whole, each from the one source element that holds its bytes. Only the
; first and the last destination element are assembled byte by byte.
 ; Elements 0, 1, 64 and 127 of the destination are read back and compared
; with what they must hold, so the result is the constant only when those
; elements are assembled correctly. Element e of the source holds x + e, so
; a byte of one of them taken from the wrong element, shifted inside the
; window, or left at its default fails its comparison.
; FOLD-LABEL: define i64 @dense_unsafe_copy(
; FOLD-NOT: @jeandle.new_array
; FOLD-NOT: call hotspotcc void @jeandle.unsafe_copy_memory
; FOLD-NOT: load
; FOLD-NOT: store
; FOLD-NOT: icmp
; FOLD: ret i64 99
; KEEP-LABEL: define i64 @dense_unsafe_copy(
; KEEP: @jeandle.new_array
; KEEP: call hotspotcc void @jeandle.unsafe_copy_memory
; KEEP: ret i64 %r
define i64 @dense_unsafe_copy(i64 %x) gc "hotspotgc" {
entry:
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12349 to ptr), i32 128, i32 1040, i32 16, i32 1048576, i1 false, i1 false)
  %dst = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12349 to ptr), i32 128, i32 1040, i32 16, i32 1048576, i1 false, i1 false)
  %v0 = add i64 %x, 0
  %g0 = getelementptr i8, ptr addrspace(1) %src, i64 16
  store atomic i64 %v0, ptr addrspace(1) %g0 unordered, align 8
  %v1 = add i64 %x, 1
  %g1 = getelementptr i8, ptr addrspace(1) %src, i64 24
  store atomic i64 %v1, ptr addrspace(1) %g1 unordered, align 8
  %v2 = add i64 %x, 2
  %g2 = getelementptr i8, ptr addrspace(1) %src, i64 32
  store atomic i64 %v2, ptr addrspace(1) %g2 unordered, align 8
  %v3 = add i64 %x, 3
  %g3 = getelementptr i8, ptr addrspace(1) %src, i64 40
  store atomic i64 %v3, ptr addrspace(1) %g3 unordered, align 8
  %v4 = add i64 %x, 4
  %g4 = getelementptr i8, ptr addrspace(1) %src, i64 48
  store atomic i64 %v4, ptr addrspace(1) %g4 unordered, align 8
  %v5 = add i64 %x, 5
  %g5 = getelementptr i8, ptr addrspace(1) %src, i64 56
  store atomic i64 %v5, ptr addrspace(1) %g5 unordered, align 8
  %v6 = add i64 %x, 6
  %g6 = getelementptr i8, ptr addrspace(1) %src, i64 64
  store atomic i64 %v6, ptr addrspace(1) %g6 unordered, align 8
  %v7 = add i64 %x, 7
  %g7 = getelementptr i8, ptr addrspace(1) %src, i64 72
  store atomic i64 %v7, ptr addrspace(1) %g7 unordered, align 8
  %v8 = add i64 %x, 8
  %g8 = getelementptr i8, ptr addrspace(1) %src, i64 80
  store atomic i64 %v8, ptr addrspace(1) %g8 unordered, align 8
  %v9 = add i64 %x, 9
  %g9 = getelementptr i8, ptr addrspace(1) %src, i64 88
  store atomic i64 %v9, ptr addrspace(1) %g9 unordered, align 8
  %v10 = add i64 %x, 10
  %g10 = getelementptr i8, ptr addrspace(1) %src, i64 96
  store atomic i64 %v10, ptr addrspace(1) %g10 unordered, align 8
  %v11 = add i64 %x, 11
  %g11 = getelementptr i8, ptr addrspace(1) %src, i64 104
  store atomic i64 %v11, ptr addrspace(1) %g11 unordered, align 8
  %v12 = add i64 %x, 12
  %g12 = getelementptr i8, ptr addrspace(1) %src, i64 112
  store atomic i64 %v12, ptr addrspace(1) %g12 unordered, align 8
  %v13 = add i64 %x, 13
  %g13 = getelementptr i8, ptr addrspace(1) %src, i64 120
  store atomic i64 %v13, ptr addrspace(1) %g13 unordered, align 8
  %v14 = add i64 %x, 14
  %g14 = getelementptr i8, ptr addrspace(1) %src, i64 128
  store atomic i64 %v14, ptr addrspace(1) %g14 unordered, align 8
  %v15 = add i64 %x, 15
  %g15 = getelementptr i8, ptr addrspace(1) %src, i64 136
  store atomic i64 %v15, ptr addrspace(1) %g15 unordered, align 8
  %v16 = add i64 %x, 16
  %g16 = getelementptr i8, ptr addrspace(1) %src, i64 144
  store atomic i64 %v16, ptr addrspace(1) %g16 unordered, align 8
  %v17 = add i64 %x, 17
  %g17 = getelementptr i8, ptr addrspace(1) %src, i64 152
  store atomic i64 %v17, ptr addrspace(1) %g17 unordered, align 8
  %v18 = add i64 %x, 18
  %g18 = getelementptr i8, ptr addrspace(1) %src, i64 160
  store atomic i64 %v18, ptr addrspace(1) %g18 unordered, align 8
  %v19 = add i64 %x, 19
  %g19 = getelementptr i8, ptr addrspace(1) %src, i64 168
  store atomic i64 %v19, ptr addrspace(1) %g19 unordered, align 8
  %v20 = add i64 %x, 20
  %g20 = getelementptr i8, ptr addrspace(1) %src, i64 176
  store atomic i64 %v20, ptr addrspace(1) %g20 unordered, align 8
  %v21 = add i64 %x, 21
  %g21 = getelementptr i8, ptr addrspace(1) %src, i64 184
  store atomic i64 %v21, ptr addrspace(1) %g21 unordered, align 8
  %v22 = add i64 %x, 22
  %g22 = getelementptr i8, ptr addrspace(1) %src, i64 192
  store atomic i64 %v22, ptr addrspace(1) %g22 unordered, align 8
  %v23 = add i64 %x, 23
  %g23 = getelementptr i8, ptr addrspace(1) %src, i64 200
  store atomic i64 %v23, ptr addrspace(1) %g23 unordered, align 8
  %v24 = add i64 %x, 24
  %g24 = getelementptr i8, ptr addrspace(1) %src, i64 208
  store atomic i64 %v24, ptr addrspace(1) %g24 unordered, align 8
  %v25 = add i64 %x, 25
  %g25 = getelementptr i8, ptr addrspace(1) %src, i64 216
  store atomic i64 %v25, ptr addrspace(1) %g25 unordered, align 8
  %v26 = add i64 %x, 26
  %g26 = getelementptr i8, ptr addrspace(1) %src, i64 224
  store atomic i64 %v26, ptr addrspace(1) %g26 unordered, align 8
  %v27 = add i64 %x, 27
  %g27 = getelementptr i8, ptr addrspace(1) %src, i64 232
  store atomic i64 %v27, ptr addrspace(1) %g27 unordered, align 8
  %v28 = add i64 %x, 28
  %g28 = getelementptr i8, ptr addrspace(1) %src, i64 240
  store atomic i64 %v28, ptr addrspace(1) %g28 unordered, align 8
  %v29 = add i64 %x, 29
  %g29 = getelementptr i8, ptr addrspace(1) %src, i64 248
  store atomic i64 %v29, ptr addrspace(1) %g29 unordered, align 8
  %v30 = add i64 %x, 30
  %g30 = getelementptr i8, ptr addrspace(1) %src, i64 256
  store atomic i64 %v30, ptr addrspace(1) %g30 unordered, align 8
  %v31 = add i64 %x, 31
  %g31 = getelementptr i8, ptr addrspace(1) %src, i64 264
  store atomic i64 %v31, ptr addrspace(1) %g31 unordered, align 8
  %v32 = add i64 %x, 32
  %g32 = getelementptr i8, ptr addrspace(1) %src, i64 272
  store atomic i64 %v32, ptr addrspace(1) %g32 unordered, align 8
  %v33 = add i64 %x, 33
  %g33 = getelementptr i8, ptr addrspace(1) %src, i64 280
  store atomic i64 %v33, ptr addrspace(1) %g33 unordered, align 8
  %v34 = add i64 %x, 34
  %g34 = getelementptr i8, ptr addrspace(1) %src, i64 288
  store atomic i64 %v34, ptr addrspace(1) %g34 unordered, align 8
  %v35 = add i64 %x, 35
  %g35 = getelementptr i8, ptr addrspace(1) %src, i64 296
  store atomic i64 %v35, ptr addrspace(1) %g35 unordered, align 8
  %v36 = add i64 %x, 36
  %g36 = getelementptr i8, ptr addrspace(1) %src, i64 304
  store atomic i64 %v36, ptr addrspace(1) %g36 unordered, align 8
  %v37 = add i64 %x, 37
  %g37 = getelementptr i8, ptr addrspace(1) %src, i64 312
  store atomic i64 %v37, ptr addrspace(1) %g37 unordered, align 8
  %v38 = add i64 %x, 38
  %g38 = getelementptr i8, ptr addrspace(1) %src, i64 320
  store atomic i64 %v38, ptr addrspace(1) %g38 unordered, align 8
  %v39 = add i64 %x, 39
  %g39 = getelementptr i8, ptr addrspace(1) %src, i64 328
  store atomic i64 %v39, ptr addrspace(1) %g39 unordered, align 8
  %v40 = add i64 %x, 40
  %g40 = getelementptr i8, ptr addrspace(1) %src, i64 336
  store atomic i64 %v40, ptr addrspace(1) %g40 unordered, align 8
  %v41 = add i64 %x, 41
  %g41 = getelementptr i8, ptr addrspace(1) %src, i64 344
  store atomic i64 %v41, ptr addrspace(1) %g41 unordered, align 8
  %v42 = add i64 %x, 42
  %g42 = getelementptr i8, ptr addrspace(1) %src, i64 352
  store atomic i64 %v42, ptr addrspace(1) %g42 unordered, align 8
  %v43 = add i64 %x, 43
  %g43 = getelementptr i8, ptr addrspace(1) %src, i64 360
  store atomic i64 %v43, ptr addrspace(1) %g43 unordered, align 8
  %v44 = add i64 %x, 44
  %g44 = getelementptr i8, ptr addrspace(1) %src, i64 368
  store atomic i64 %v44, ptr addrspace(1) %g44 unordered, align 8
  %v45 = add i64 %x, 45
  %g45 = getelementptr i8, ptr addrspace(1) %src, i64 376
  store atomic i64 %v45, ptr addrspace(1) %g45 unordered, align 8
  %v46 = add i64 %x, 46
  %g46 = getelementptr i8, ptr addrspace(1) %src, i64 384
  store atomic i64 %v46, ptr addrspace(1) %g46 unordered, align 8
  %v47 = add i64 %x, 47
  %g47 = getelementptr i8, ptr addrspace(1) %src, i64 392
  store atomic i64 %v47, ptr addrspace(1) %g47 unordered, align 8
  %v48 = add i64 %x, 48
  %g48 = getelementptr i8, ptr addrspace(1) %src, i64 400
  store atomic i64 %v48, ptr addrspace(1) %g48 unordered, align 8
  %v49 = add i64 %x, 49
  %g49 = getelementptr i8, ptr addrspace(1) %src, i64 408
  store atomic i64 %v49, ptr addrspace(1) %g49 unordered, align 8
  %v50 = add i64 %x, 50
  %g50 = getelementptr i8, ptr addrspace(1) %src, i64 416
  store atomic i64 %v50, ptr addrspace(1) %g50 unordered, align 8
  %v51 = add i64 %x, 51
  %g51 = getelementptr i8, ptr addrspace(1) %src, i64 424
  store atomic i64 %v51, ptr addrspace(1) %g51 unordered, align 8
  %v52 = add i64 %x, 52
  %g52 = getelementptr i8, ptr addrspace(1) %src, i64 432
  store atomic i64 %v52, ptr addrspace(1) %g52 unordered, align 8
  %v53 = add i64 %x, 53
  %g53 = getelementptr i8, ptr addrspace(1) %src, i64 440
  store atomic i64 %v53, ptr addrspace(1) %g53 unordered, align 8
  %v54 = add i64 %x, 54
  %g54 = getelementptr i8, ptr addrspace(1) %src, i64 448
  store atomic i64 %v54, ptr addrspace(1) %g54 unordered, align 8
  %v55 = add i64 %x, 55
  %g55 = getelementptr i8, ptr addrspace(1) %src, i64 456
  store atomic i64 %v55, ptr addrspace(1) %g55 unordered, align 8
  %v56 = add i64 %x, 56
  %g56 = getelementptr i8, ptr addrspace(1) %src, i64 464
  store atomic i64 %v56, ptr addrspace(1) %g56 unordered, align 8
  %v57 = add i64 %x, 57
  %g57 = getelementptr i8, ptr addrspace(1) %src, i64 472
  store atomic i64 %v57, ptr addrspace(1) %g57 unordered, align 8
  %v58 = add i64 %x, 58
  %g58 = getelementptr i8, ptr addrspace(1) %src, i64 480
  store atomic i64 %v58, ptr addrspace(1) %g58 unordered, align 8
  %v59 = add i64 %x, 59
  %g59 = getelementptr i8, ptr addrspace(1) %src, i64 488
  store atomic i64 %v59, ptr addrspace(1) %g59 unordered, align 8
  %v60 = add i64 %x, 60
  %g60 = getelementptr i8, ptr addrspace(1) %src, i64 496
  store atomic i64 %v60, ptr addrspace(1) %g60 unordered, align 8
  %v61 = add i64 %x, 61
  %g61 = getelementptr i8, ptr addrspace(1) %src, i64 504
  store atomic i64 %v61, ptr addrspace(1) %g61 unordered, align 8
  %v62 = add i64 %x, 62
  %g62 = getelementptr i8, ptr addrspace(1) %src, i64 512
  store atomic i64 %v62, ptr addrspace(1) %g62 unordered, align 8
  %v63 = add i64 %x, 63
  %g63 = getelementptr i8, ptr addrspace(1) %src, i64 520
  store atomic i64 %v63, ptr addrspace(1) %g63 unordered, align 8
  %v64 = add i64 %x, 64
  %g64 = getelementptr i8, ptr addrspace(1) %src, i64 528
  store atomic i64 %v64, ptr addrspace(1) %g64 unordered, align 8
  %v65 = add i64 %x, 65
  %g65 = getelementptr i8, ptr addrspace(1) %src, i64 536
  store atomic i64 %v65, ptr addrspace(1) %g65 unordered, align 8
  %v66 = add i64 %x, 66
  %g66 = getelementptr i8, ptr addrspace(1) %src, i64 544
  store atomic i64 %v66, ptr addrspace(1) %g66 unordered, align 8
  %v67 = add i64 %x, 67
  %g67 = getelementptr i8, ptr addrspace(1) %src, i64 552
  store atomic i64 %v67, ptr addrspace(1) %g67 unordered, align 8
  %v68 = add i64 %x, 68
  %g68 = getelementptr i8, ptr addrspace(1) %src, i64 560
  store atomic i64 %v68, ptr addrspace(1) %g68 unordered, align 8
  %v69 = add i64 %x, 69
  %g69 = getelementptr i8, ptr addrspace(1) %src, i64 568
  store atomic i64 %v69, ptr addrspace(1) %g69 unordered, align 8
  %v70 = add i64 %x, 70
  %g70 = getelementptr i8, ptr addrspace(1) %src, i64 576
  store atomic i64 %v70, ptr addrspace(1) %g70 unordered, align 8
  %v71 = add i64 %x, 71
  %g71 = getelementptr i8, ptr addrspace(1) %src, i64 584
  store atomic i64 %v71, ptr addrspace(1) %g71 unordered, align 8
  %v72 = add i64 %x, 72
  %g72 = getelementptr i8, ptr addrspace(1) %src, i64 592
  store atomic i64 %v72, ptr addrspace(1) %g72 unordered, align 8
  %v73 = add i64 %x, 73
  %g73 = getelementptr i8, ptr addrspace(1) %src, i64 600
  store atomic i64 %v73, ptr addrspace(1) %g73 unordered, align 8
  %v74 = add i64 %x, 74
  %g74 = getelementptr i8, ptr addrspace(1) %src, i64 608
  store atomic i64 %v74, ptr addrspace(1) %g74 unordered, align 8
  %v75 = add i64 %x, 75
  %g75 = getelementptr i8, ptr addrspace(1) %src, i64 616
  store atomic i64 %v75, ptr addrspace(1) %g75 unordered, align 8
  %v76 = add i64 %x, 76
  %g76 = getelementptr i8, ptr addrspace(1) %src, i64 624
  store atomic i64 %v76, ptr addrspace(1) %g76 unordered, align 8
  %v77 = add i64 %x, 77
  %g77 = getelementptr i8, ptr addrspace(1) %src, i64 632
  store atomic i64 %v77, ptr addrspace(1) %g77 unordered, align 8
  %v78 = add i64 %x, 78
  %g78 = getelementptr i8, ptr addrspace(1) %src, i64 640
  store atomic i64 %v78, ptr addrspace(1) %g78 unordered, align 8
  %v79 = add i64 %x, 79
  %g79 = getelementptr i8, ptr addrspace(1) %src, i64 648
  store atomic i64 %v79, ptr addrspace(1) %g79 unordered, align 8
  %v80 = add i64 %x, 80
  %g80 = getelementptr i8, ptr addrspace(1) %src, i64 656
  store atomic i64 %v80, ptr addrspace(1) %g80 unordered, align 8
  %v81 = add i64 %x, 81
  %g81 = getelementptr i8, ptr addrspace(1) %src, i64 664
  store atomic i64 %v81, ptr addrspace(1) %g81 unordered, align 8
  %v82 = add i64 %x, 82
  %g82 = getelementptr i8, ptr addrspace(1) %src, i64 672
  store atomic i64 %v82, ptr addrspace(1) %g82 unordered, align 8
  %v83 = add i64 %x, 83
  %g83 = getelementptr i8, ptr addrspace(1) %src, i64 680
  store atomic i64 %v83, ptr addrspace(1) %g83 unordered, align 8
  %v84 = add i64 %x, 84
  %g84 = getelementptr i8, ptr addrspace(1) %src, i64 688
  store atomic i64 %v84, ptr addrspace(1) %g84 unordered, align 8
  %v85 = add i64 %x, 85
  %g85 = getelementptr i8, ptr addrspace(1) %src, i64 696
  store atomic i64 %v85, ptr addrspace(1) %g85 unordered, align 8
  %v86 = add i64 %x, 86
  %g86 = getelementptr i8, ptr addrspace(1) %src, i64 704
  store atomic i64 %v86, ptr addrspace(1) %g86 unordered, align 8
  %v87 = add i64 %x, 87
  %g87 = getelementptr i8, ptr addrspace(1) %src, i64 712
  store atomic i64 %v87, ptr addrspace(1) %g87 unordered, align 8
  %v88 = add i64 %x, 88
  %g88 = getelementptr i8, ptr addrspace(1) %src, i64 720
  store atomic i64 %v88, ptr addrspace(1) %g88 unordered, align 8
  %v89 = add i64 %x, 89
  %g89 = getelementptr i8, ptr addrspace(1) %src, i64 728
  store atomic i64 %v89, ptr addrspace(1) %g89 unordered, align 8
  %v90 = add i64 %x, 90
  %g90 = getelementptr i8, ptr addrspace(1) %src, i64 736
  store atomic i64 %v90, ptr addrspace(1) %g90 unordered, align 8
  %v91 = add i64 %x, 91
  %g91 = getelementptr i8, ptr addrspace(1) %src, i64 744
  store atomic i64 %v91, ptr addrspace(1) %g91 unordered, align 8
  %v92 = add i64 %x, 92
  %g92 = getelementptr i8, ptr addrspace(1) %src, i64 752
  store atomic i64 %v92, ptr addrspace(1) %g92 unordered, align 8
  %v93 = add i64 %x, 93
  %g93 = getelementptr i8, ptr addrspace(1) %src, i64 760
  store atomic i64 %v93, ptr addrspace(1) %g93 unordered, align 8
  %v94 = add i64 %x, 94
  %g94 = getelementptr i8, ptr addrspace(1) %src, i64 768
  store atomic i64 %v94, ptr addrspace(1) %g94 unordered, align 8
  %v95 = add i64 %x, 95
  %g95 = getelementptr i8, ptr addrspace(1) %src, i64 776
  store atomic i64 %v95, ptr addrspace(1) %g95 unordered, align 8
  %v96 = add i64 %x, 96
  %g96 = getelementptr i8, ptr addrspace(1) %src, i64 784
  store atomic i64 %v96, ptr addrspace(1) %g96 unordered, align 8
  %v97 = add i64 %x, 97
  %g97 = getelementptr i8, ptr addrspace(1) %src, i64 792
  store atomic i64 %v97, ptr addrspace(1) %g97 unordered, align 8
  %v98 = add i64 %x, 98
  %g98 = getelementptr i8, ptr addrspace(1) %src, i64 800
  store atomic i64 %v98, ptr addrspace(1) %g98 unordered, align 8
  %v99 = add i64 %x, 99
  %g99 = getelementptr i8, ptr addrspace(1) %src, i64 808
  store atomic i64 %v99, ptr addrspace(1) %g99 unordered, align 8
  %v100 = add i64 %x, 100
  %g100 = getelementptr i8, ptr addrspace(1) %src, i64 816
  store atomic i64 %v100, ptr addrspace(1) %g100 unordered, align 8
  %v101 = add i64 %x, 101
  %g101 = getelementptr i8, ptr addrspace(1) %src, i64 824
  store atomic i64 %v101, ptr addrspace(1) %g101 unordered, align 8
  %v102 = add i64 %x, 102
  %g102 = getelementptr i8, ptr addrspace(1) %src, i64 832
  store atomic i64 %v102, ptr addrspace(1) %g102 unordered, align 8
  %v103 = add i64 %x, 103
  %g103 = getelementptr i8, ptr addrspace(1) %src, i64 840
  store atomic i64 %v103, ptr addrspace(1) %g103 unordered, align 8
  %v104 = add i64 %x, 104
  %g104 = getelementptr i8, ptr addrspace(1) %src, i64 848
  store atomic i64 %v104, ptr addrspace(1) %g104 unordered, align 8
  %v105 = add i64 %x, 105
  %g105 = getelementptr i8, ptr addrspace(1) %src, i64 856
  store atomic i64 %v105, ptr addrspace(1) %g105 unordered, align 8
  %v106 = add i64 %x, 106
  %g106 = getelementptr i8, ptr addrspace(1) %src, i64 864
  store atomic i64 %v106, ptr addrspace(1) %g106 unordered, align 8
  %v107 = add i64 %x, 107
  %g107 = getelementptr i8, ptr addrspace(1) %src, i64 872
  store atomic i64 %v107, ptr addrspace(1) %g107 unordered, align 8
  %v108 = add i64 %x, 108
  %g108 = getelementptr i8, ptr addrspace(1) %src, i64 880
  store atomic i64 %v108, ptr addrspace(1) %g108 unordered, align 8
  %v109 = add i64 %x, 109
  %g109 = getelementptr i8, ptr addrspace(1) %src, i64 888
  store atomic i64 %v109, ptr addrspace(1) %g109 unordered, align 8
  %v110 = add i64 %x, 110
  %g110 = getelementptr i8, ptr addrspace(1) %src, i64 896
  store atomic i64 %v110, ptr addrspace(1) %g110 unordered, align 8
  %v111 = add i64 %x, 111
  %g111 = getelementptr i8, ptr addrspace(1) %src, i64 904
  store atomic i64 %v111, ptr addrspace(1) %g111 unordered, align 8
  %v112 = add i64 %x, 112
  %g112 = getelementptr i8, ptr addrspace(1) %src, i64 912
  store atomic i64 %v112, ptr addrspace(1) %g112 unordered, align 8
  %v113 = add i64 %x, 113
  %g113 = getelementptr i8, ptr addrspace(1) %src, i64 920
  store atomic i64 %v113, ptr addrspace(1) %g113 unordered, align 8
  %v114 = add i64 %x, 114
  %g114 = getelementptr i8, ptr addrspace(1) %src, i64 928
  store atomic i64 %v114, ptr addrspace(1) %g114 unordered, align 8
  %v115 = add i64 %x, 115
  %g115 = getelementptr i8, ptr addrspace(1) %src, i64 936
  store atomic i64 %v115, ptr addrspace(1) %g115 unordered, align 8
  %v116 = add i64 %x, 116
  %g116 = getelementptr i8, ptr addrspace(1) %src, i64 944
  store atomic i64 %v116, ptr addrspace(1) %g116 unordered, align 8
  %v117 = add i64 %x, 117
  %g117 = getelementptr i8, ptr addrspace(1) %src, i64 952
  store atomic i64 %v117, ptr addrspace(1) %g117 unordered, align 8
  %v118 = add i64 %x, 118
  %g118 = getelementptr i8, ptr addrspace(1) %src, i64 960
  store atomic i64 %v118, ptr addrspace(1) %g118 unordered, align 8
  %v119 = add i64 %x, 119
  %g119 = getelementptr i8, ptr addrspace(1) %src, i64 968
  store atomic i64 %v119, ptr addrspace(1) %g119 unordered, align 8
  %v120 = add i64 %x, 120
  %g120 = getelementptr i8, ptr addrspace(1) %src, i64 976
  store atomic i64 %v120, ptr addrspace(1) %g120 unordered, align 8
  %v121 = add i64 %x, 121
  %g121 = getelementptr i8, ptr addrspace(1) %src, i64 984
  store atomic i64 %v121, ptr addrspace(1) %g121 unordered, align 8
  %v122 = add i64 %x, 122
  %g122 = getelementptr i8, ptr addrspace(1) %src, i64 992
  store atomic i64 %v122, ptr addrspace(1) %g122 unordered, align 8
  %v123 = add i64 %x, 123
  %g123 = getelementptr i8, ptr addrspace(1) %src, i64 1000
  store atomic i64 %v123, ptr addrspace(1) %g123 unordered, align 8
  %v124 = add i64 %x, 124
  %g124 = getelementptr i8, ptr addrspace(1) %src, i64 1008
  store atomic i64 %v124, ptr addrspace(1) %g124 unordered, align 8
  %v125 = add i64 %x, 125
  %g125 = getelementptr i8, ptr addrspace(1) %src, i64 1016
  store atomic i64 %v125, ptr addrspace(1) %g125 unordered, align 8
  %v126 = add i64 %x, 126
  %g126 = getelementptr i8, ptr addrspace(1) %src, i64 1024
  store atomic i64 %v126, ptr addrspace(1) %g126 unordered, align 8
  %v127 = add i64 %x, 127
  %g127 = getelementptr i8, ptr addrspace(1) %src, i64 1032
  store atomic i64 %v127, ptr addrspace(1) %g127 unordered, align 8
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %src, i64 20, ptr addrspace(1) %dst, i64 20, i64 1016, i1 false, i1 false)
  %q0 = getelementptr i8, ptr addrspace(1) %dst, i64 16
  %l0 = load i64, ptr addrspace(1) %q0, align 8
  %w1 = and i64 %l0, 255
  %c1 = icmp eq i64 %w1, 0
  %s2 = lshr i64 %l0, 24
  %w2 = and i64 %s2, 255
  %c2 = icmp eq i64 %w2, 0
  %s3 = lshr i64 %l0, 32
  %w3 = and i64 %s3, 255
  %t3 = lshr i64 %v0, 32
  %k3 = and i64 %t3, 255
  %c3 = icmp eq i64 %w3, %k3
  %s4 = lshr i64 %l0, 56
  %w4 = and i64 %s4, 255
  %t4 = lshr i64 %v0, 56
  %k4 = and i64 %t4, 255
  %c4 = icmp eq i64 %w4, %k4
  %o5 = and i1 %c1, %c2
  %o6 = and i1 %o5, %c3
  %o7 = and i1 %o6, %c4
  %q8 = getelementptr i8, ptr addrspace(1) %dst, i64 24
  %l8 = load i64, ptr addrspace(1) %q8, align 8
  %w9 = and i64 %l8, 255
  %k9 = and i64 %v1, 255
  %c9 = icmp eq i64 %w9, %k9
  %s10 = lshr i64 %l8, 24
  %w10 = and i64 %s10, 255
  %t10 = lshr i64 %v1, 24
  %k10 = and i64 %t10, 255
  %c10 = icmp eq i64 %w10, %k10
  %o11 = and i1 %o7, %c9
  %o12 = and i1 %o11, %c10
  %q13 = getelementptr i8, ptr addrspace(1) %dst, i64 528
  %l13 = load i64, ptr addrspace(1) %q13, align 8
  %c14 = icmp eq i64 %l13, %v64
  %o15 = and i1 %o12, %c14
  %q16 = getelementptr i8, ptr addrspace(1) %dst, i64 1032
  %l16 = load i64, ptr addrspace(1) %q16, align 8
  %w17 = and i64 %l16, 255
  %k17 = and i64 %v127, 255
  %c17 = icmp eq i64 %w17, %k17
  %s18 = lshr i64 %l16, 24
  %w18 = and i64 %s18, 255
  %t18 = lshr i64 %v127, 24
  %k18 = and i64 %t18, 255
  %c18 = icmp eq i64 %w18, %k18
  %s19 = lshr i64 %l16, 32
  %w19 = and i64 %s19, 255
  %c19 = icmp eq i64 %w19, 0
  %s20 = lshr i64 %l16, 56
  %w20 = and i64 %s20, 255
  %c20 = icmp eq i64 %w20, 0
  %o21 = and i1 %o15, %c17
  %o22 = and i1 %o21, %c18
  %o23 = and i1 %o22, %c19
  %o24 = and i1 %o23, %c20
  %r = select i1 %o24, i64 99, i64 -1
  ret i64 %r
}

; The same two arrays and the same 1016 bytes, with the source window at the
; element alignment and the destination window one byte later. No destination
; element is supplied by a single source element: each one is assembled from
; the last byte of one source element and the first 7 bytes of the next, so
; the fold reads all 1016 bytes one at a time. That is the most code a copied
; byte costs.
 ; Elements 0, 64 and 127 of the destination are read back and compared with
; what they must hold, so the result is the constant only when those elements
; are assembled correctly. Element e of the source holds x + e, so a byte of
; one of them taken from the wrong element, shifted inside the window, or
; left at its default fails its comparison.
; FOLD-LABEL: define i64 @dense_unsafe_copy_shifted(
; FOLD-NOT: @jeandle.new_array
; FOLD-NOT: call hotspotcc void @jeandle.unsafe_copy_memory
; FOLD-NOT: load
; FOLD-NOT: store
; FOLD-NOT: icmp
; FOLD: ret i64 99
; KEEP-LABEL: define i64 @dense_unsafe_copy_shifted(
; KEEP: @jeandle.new_array
; KEEP: call hotspotcc void @jeandle.unsafe_copy_memory
; KEEP: ret i64 %r
define i64 @dense_unsafe_copy_shifted(i64 %x) gc "hotspotgc" {
entry:
  %src = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12349 to ptr), i32 128, i32 1040, i32 16, i32 1048576, i1 false, i1 false)
  %dst = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12349 to ptr), i32 128, i32 1040, i32 16, i32 1048576, i1 false, i1 false)
  %v0 = add i64 %x, 0
  %g0 = getelementptr i8, ptr addrspace(1) %src, i64 16
  store atomic i64 %v0, ptr addrspace(1) %g0 unordered, align 8
  %v1 = add i64 %x, 1
  %g1 = getelementptr i8, ptr addrspace(1) %src, i64 24
  store atomic i64 %v1, ptr addrspace(1) %g1 unordered, align 8
  %v2 = add i64 %x, 2
  %g2 = getelementptr i8, ptr addrspace(1) %src, i64 32
  store atomic i64 %v2, ptr addrspace(1) %g2 unordered, align 8
  %v3 = add i64 %x, 3
  %g3 = getelementptr i8, ptr addrspace(1) %src, i64 40
  store atomic i64 %v3, ptr addrspace(1) %g3 unordered, align 8
  %v4 = add i64 %x, 4
  %g4 = getelementptr i8, ptr addrspace(1) %src, i64 48
  store atomic i64 %v4, ptr addrspace(1) %g4 unordered, align 8
  %v5 = add i64 %x, 5
  %g5 = getelementptr i8, ptr addrspace(1) %src, i64 56
  store atomic i64 %v5, ptr addrspace(1) %g5 unordered, align 8
  %v6 = add i64 %x, 6
  %g6 = getelementptr i8, ptr addrspace(1) %src, i64 64
  store atomic i64 %v6, ptr addrspace(1) %g6 unordered, align 8
  %v7 = add i64 %x, 7
  %g7 = getelementptr i8, ptr addrspace(1) %src, i64 72
  store atomic i64 %v7, ptr addrspace(1) %g7 unordered, align 8
  %v8 = add i64 %x, 8
  %g8 = getelementptr i8, ptr addrspace(1) %src, i64 80
  store atomic i64 %v8, ptr addrspace(1) %g8 unordered, align 8
  %v9 = add i64 %x, 9
  %g9 = getelementptr i8, ptr addrspace(1) %src, i64 88
  store atomic i64 %v9, ptr addrspace(1) %g9 unordered, align 8
  %v10 = add i64 %x, 10
  %g10 = getelementptr i8, ptr addrspace(1) %src, i64 96
  store atomic i64 %v10, ptr addrspace(1) %g10 unordered, align 8
  %v11 = add i64 %x, 11
  %g11 = getelementptr i8, ptr addrspace(1) %src, i64 104
  store atomic i64 %v11, ptr addrspace(1) %g11 unordered, align 8
  %v12 = add i64 %x, 12
  %g12 = getelementptr i8, ptr addrspace(1) %src, i64 112
  store atomic i64 %v12, ptr addrspace(1) %g12 unordered, align 8
  %v13 = add i64 %x, 13
  %g13 = getelementptr i8, ptr addrspace(1) %src, i64 120
  store atomic i64 %v13, ptr addrspace(1) %g13 unordered, align 8
  %v14 = add i64 %x, 14
  %g14 = getelementptr i8, ptr addrspace(1) %src, i64 128
  store atomic i64 %v14, ptr addrspace(1) %g14 unordered, align 8
  %v15 = add i64 %x, 15
  %g15 = getelementptr i8, ptr addrspace(1) %src, i64 136
  store atomic i64 %v15, ptr addrspace(1) %g15 unordered, align 8
  %v16 = add i64 %x, 16
  %g16 = getelementptr i8, ptr addrspace(1) %src, i64 144
  store atomic i64 %v16, ptr addrspace(1) %g16 unordered, align 8
  %v17 = add i64 %x, 17
  %g17 = getelementptr i8, ptr addrspace(1) %src, i64 152
  store atomic i64 %v17, ptr addrspace(1) %g17 unordered, align 8
  %v18 = add i64 %x, 18
  %g18 = getelementptr i8, ptr addrspace(1) %src, i64 160
  store atomic i64 %v18, ptr addrspace(1) %g18 unordered, align 8
  %v19 = add i64 %x, 19
  %g19 = getelementptr i8, ptr addrspace(1) %src, i64 168
  store atomic i64 %v19, ptr addrspace(1) %g19 unordered, align 8
  %v20 = add i64 %x, 20
  %g20 = getelementptr i8, ptr addrspace(1) %src, i64 176
  store atomic i64 %v20, ptr addrspace(1) %g20 unordered, align 8
  %v21 = add i64 %x, 21
  %g21 = getelementptr i8, ptr addrspace(1) %src, i64 184
  store atomic i64 %v21, ptr addrspace(1) %g21 unordered, align 8
  %v22 = add i64 %x, 22
  %g22 = getelementptr i8, ptr addrspace(1) %src, i64 192
  store atomic i64 %v22, ptr addrspace(1) %g22 unordered, align 8
  %v23 = add i64 %x, 23
  %g23 = getelementptr i8, ptr addrspace(1) %src, i64 200
  store atomic i64 %v23, ptr addrspace(1) %g23 unordered, align 8
  %v24 = add i64 %x, 24
  %g24 = getelementptr i8, ptr addrspace(1) %src, i64 208
  store atomic i64 %v24, ptr addrspace(1) %g24 unordered, align 8
  %v25 = add i64 %x, 25
  %g25 = getelementptr i8, ptr addrspace(1) %src, i64 216
  store atomic i64 %v25, ptr addrspace(1) %g25 unordered, align 8
  %v26 = add i64 %x, 26
  %g26 = getelementptr i8, ptr addrspace(1) %src, i64 224
  store atomic i64 %v26, ptr addrspace(1) %g26 unordered, align 8
  %v27 = add i64 %x, 27
  %g27 = getelementptr i8, ptr addrspace(1) %src, i64 232
  store atomic i64 %v27, ptr addrspace(1) %g27 unordered, align 8
  %v28 = add i64 %x, 28
  %g28 = getelementptr i8, ptr addrspace(1) %src, i64 240
  store atomic i64 %v28, ptr addrspace(1) %g28 unordered, align 8
  %v29 = add i64 %x, 29
  %g29 = getelementptr i8, ptr addrspace(1) %src, i64 248
  store atomic i64 %v29, ptr addrspace(1) %g29 unordered, align 8
  %v30 = add i64 %x, 30
  %g30 = getelementptr i8, ptr addrspace(1) %src, i64 256
  store atomic i64 %v30, ptr addrspace(1) %g30 unordered, align 8
  %v31 = add i64 %x, 31
  %g31 = getelementptr i8, ptr addrspace(1) %src, i64 264
  store atomic i64 %v31, ptr addrspace(1) %g31 unordered, align 8
  %v32 = add i64 %x, 32
  %g32 = getelementptr i8, ptr addrspace(1) %src, i64 272
  store atomic i64 %v32, ptr addrspace(1) %g32 unordered, align 8
  %v33 = add i64 %x, 33
  %g33 = getelementptr i8, ptr addrspace(1) %src, i64 280
  store atomic i64 %v33, ptr addrspace(1) %g33 unordered, align 8
  %v34 = add i64 %x, 34
  %g34 = getelementptr i8, ptr addrspace(1) %src, i64 288
  store atomic i64 %v34, ptr addrspace(1) %g34 unordered, align 8
  %v35 = add i64 %x, 35
  %g35 = getelementptr i8, ptr addrspace(1) %src, i64 296
  store atomic i64 %v35, ptr addrspace(1) %g35 unordered, align 8
  %v36 = add i64 %x, 36
  %g36 = getelementptr i8, ptr addrspace(1) %src, i64 304
  store atomic i64 %v36, ptr addrspace(1) %g36 unordered, align 8
  %v37 = add i64 %x, 37
  %g37 = getelementptr i8, ptr addrspace(1) %src, i64 312
  store atomic i64 %v37, ptr addrspace(1) %g37 unordered, align 8
  %v38 = add i64 %x, 38
  %g38 = getelementptr i8, ptr addrspace(1) %src, i64 320
  store atomic i64 %v38, ptr addrspace(1) %g38 unordered, align 8
  %v39 = add i64 %x, 39
  %g39 = getelementptr i8, ptr addrspace(1) %src, i64 328
  store atomic i64 %v39, ptr addrspace(1) %g39 unordered, align 8
  %v40 = add i64 %x, 40
  %g40 = getelementptr i8, ptr addrspace(1) %src, i64 336
  store atomic i64 %v40, ptr addrspace(1) %g40 unordered, align 8
  %v41 = add i64 %x, 41
  %g41 = getelementptr i8, ptr addrspace(1) %src, i64 344
  store atomic i64 %v41, ptr addrspace(1) %g41 unordered, align 8
  %v42 = add i64 %x, 42
  %g42 = getelementptr i8, ptr addrspace(1) %src, i64 352
  store atomic i64 %v42, ptr addrspace(1) %g42 unordered, align 8
  %v43 = add i64 %x, 43
  %g43 = getelementptr i8, ptr addrspace(1) %src, i64 360
  store atomic i64 %v43, ptr addrspace(1) %g43 unordered, align 8
  %v44 = add i64 %x, 44
  %g44 = getelementptr i8, ptr addrspace(1) %src, i64 368
  store atomic i64 %v44, ptr addrspace(1) %g44 unordered, align 8
  %v45 = add i64 %x, 45
  %g45 = getelementptr i8, ptr addrspace(1) %src, i64 376
  store atomic i64 %v45, ptr addrspace(1) %g45 unordered, align 8
  %v46 = add i64 %x, 46
  %g46 = getelementptr i8, ptr addrspace(1) %src, i64 384
  store atomic i64 %v46, ptr addrspace(1) %g46 unordered, align 8
  %v47 = add i64 %x, 47
  %g47 = getelementptr i8, ptr addrspace(1) %src, i64 392
  store atomic i64 %v47, ptr addrspace(1) %g47 unordered, align 8
  %v48 = add i64 %x, 48
  %g48 = getelementptr i8, ptr addrspace(1) %src, i64 400
  store atomic i64 %v48, ptr addrspace(1) %g48 unordered, align 8
  %v49 = add i64 %x, 49
  %g49 = getelementptr i8, ptr addrspace(1) %src, i64 408
  store atomic i64 %v49, ptr addrspace(1) %g49 unordered, align 8
  %v50 = add i64 %x, 50
  %g50 = getelementptr i8, ptr addrspace(1) %src, i64 416
  store atomic i64 %v50, ptr addrspace(1) %g50 unordered, align 8
  %v51 = add i64 %x, 51
  %g51 = getelementptr i8, ptr addrspace(1) %src, i64 424
  store atomic i64 %v51, ptr addrspace(1) %g51 unordered, align 8
  %v52 = add i64 %x, 52
  %g52 = getelementptr i8, ptr addrspace(1) %src, i64 432
  store atomic i64 %v52, ptr addrspace(1) %g52 unordered, align 8
  %v53 = add i64 %x, 53
  %g53 = getelementptr i8, ptr addrspace(1) %src, i64 440
  store atomic i64 %v53, ptr addrspace(1) %g53 unordered, align 8
  %v54 = add i64 %x, 54
  %g54 = getelementptr i8, ptr addrspace(1) %src, i64 448
  store atomic i64 %v54, ptr addrspace(1) %g54 unordered, align 8
  %v55 = add i64 %x, 55
  %g55 = getelementptr i8, ptr addrspace(1) %src, i64 456
  store atomic i64 %v55, ptr addrspace(1) %g55 unordered, align 8
  %v56 = add i64 %x, 56
  %g56 = getelementptr i8, ptr addrspace(1) %src, i64 464
  store atomic i64 %v56, ptr addrspace(1) %g56 unordered, align 8
  %v57 = add i64 %x, 57
  %g57 = getelementptr i8, ptr addrspace(1) %src, i64 472
  store atomic i64 %v57, ptr addrspace(1) %g57 unordered, align 8
  %v58 = add i64 %x, 58
  %g58 = getelementptr i8, ptr addrspace(1) %src, i64 480
  store atomic i64 %v58, ptr addrspace(1) %g58 unordered, align 8
  %v59 = add i64 %x, 59
  %g59 = getelementptr i8, ptr addrspace(1) %src, i64 488
  store atomic i64 %v59, ptr addrspace(1) %g59 unordered, align 8
  %v60 = add i64 %x, 60
  %g60 = getelementptr i8, ptr addrspace(1) %src, i64 496
  store atomic i64 %v60, ptr addrspace(1) %g60 unordered, align 8
  %v61 = add i64 %x, 61
  %g61 = getelementptr i8, ptr addrspace(1) %src, i64 504
  store atomic i64 %v61, ptr addrspace(1) %g61 unordered, align 8
  %v62 = add i64 %x, 62
  %g62 = getelementptr i8, ptr addrspace(1) %src, i64 512
  store atomic i64 %v62, ptr addrspace(1) %g62 unordered, align 8
  %v63 = add i64 %x, 63
  %g63 = getelementptr i8, ptr addrspace(1) %src, i64 520
  store atomic i64 %v63, ptr addrspace(1) %g63 unordered, align 8
  %v64 = add i64 %x, 64
  %g64 = getelementptr i8, ptr addrspace(1) %src, i64 528
  store atomic i64 %v64, ptr addrspace(1) %g64 unordered, align 8
  %v65 = add i64 %x, 65
  %g65 = getelementptr i8, ptr addrspace(1) %src, i64 536
  store atomic i64 %v65, ptr addrspace(1) %g65 unordered, align 8
  %v66 = add i64 %x, 66
  %g66 = getelementptr i8, ptr addrspace(1) %src, i64 544
  store atomic i64 %v66, ptr addrspace(1) %g66 unordered, align 8
  %v67 = add i64 %x, 67
  %g67 = getelementptr i8, ptr addrspace(1) %src, i64 552
  store atomic i64 %v67, ptr addrspace(1) %g67 unordered, align 8
  %v68 = add i64 %x, 68
  %g68 = getelementptr i8, ptr addrspace(1) %src, i64 560
  store atomic i64 %v68, ptr addrspace(1) %g68 unordered, align 8
  %v69 = add i64 %x, 69
  %g69 = getelementptr i8, ptr addrspace(1) %src, i64 568
  store atomic i64 %v69, ptr addrspace(1) %g69 unordered, align 8
  %v70 = add i64 %x, 70
  %g70 = getelementptr i8, ptr addrspace(1) %src, i64 576
  store atomic i64 %v70, ptr addrspace(1) %g70 unordered, align 8
  %v71 = add i64 %x, 71
  %g71 = getelementptr i8, ptr addrspace(1) %src, i64 584
  store atomic i64 %v71, ptr addrspace(1) %g71 unordered, align 8
  %v72 = add i64 %x, 72
  %g72 = getelementptr i8, ptr addrspace(1) %src, i64 592
  store atomic i64 %v72, ptr addrspace(1) %g72 unordered, align 8
  %v73 = add i64 %x, 73
  %g73 = getelementptr i8, ptr addrspace(1) %src, i64 600
  store atomic i64 %v73, ptr addrspace(1) %g73 unordered, align 8
  %v74 = add i64 %x, 74
  %g74 = getelementptr i8, ptr addrspace(1) %src, i64 608
  store atomic i64 %v74, ptr addrspace(1) %g74 unordered, align 8
  %v75 = add i64 %x, 75
  %g75 = getelementptr i8, ptr addrspace(1) %src, i64 616
  store atomic i64 %v75, ptr addrspace(1) %g75 unordered, align 8
  %v76 = add i64 %x, 76
  %g76 = getelementptr i8, ptr addrspace(1) %src, i64 624
  store atomic i64 %v76, ptr addrspace(1) %g76 unordered, align 8
  %v77 = add i64 %x, 77
  %g77 = getelementptr i8, ptr addrspace(1) %src, i64 632
  store atomic i64 %v77, ptr addrspace(1) %g77 unordered, align 8
  %v78 = add i64 %x, 78
  %g78 = getelementptr i8, ptr addrspace(1) %src, i64 640
  store atomic i64 %v78, ptr addrspace(1) %g78 unordered, align 8
  %v79 = add i64 %x, 79
  %g79 = getelementptr i8, ptr addrspace(1) %src, i64 648
  store atomic i64 %v79, ptr addrspace(1) %g79 unordered, align 8
  %v80 = add i64 %x, 80
  %g80 = getelementptr i8, ptr addrspace(1) %src, i64 656
  store atomic i64 %v80, ptr addrspace(1) %g80 unordered, align 8
  %v81 = add i64 %x, 81
  %g81 = getelementptr i8, ptr addrspace(1) %src, i64 664
  store atomic i64 %v81, ptr addrspace(1) %g81 unordered, align 8
  %v82 = add i64 %x, 82
  %g82 = getelementptr i8, ptr addrspace(1) %src, i64 672
  store atomic i64 %v82, ptr addrspace(1) %g82 unordered, align 8
  %v83 = add i64 %x, 83
  %g83 = getelementptr i8, ptr addrspace(1) %src, i64 680
  store atomic i64 %v83, ptr addrspace(1) %g83 unordered, align 8
  %v84 = add i64 %x, 84
  %g84 = getelementptr i8, ptr addrspace(1) %src, i64 688
  store atomic i64 %v84, ptr addrspace(1) %g84 unordered, align 8
  %v85 = add i64 %x, 85
  %g85 = getelementptr i8, ptr addrspace(1) %src, i64 696
  store atomic i64 %v85, ptr addrspace(1) %g85 unordered, align 8
  %v86 = add i64 %x, 86
  %g86 = getelementptr i8, ptr addrspace(1) %src, i64 704
  store atomic i64 %v86, ptr addrspace(1) %g86 unordered, align 8
  %v87 = add i64 %x, 87
  %g87 = getelementptr i8, ptr addrspace(1) %src, i64 712
  store atomic i64 %v87, ptr addrspace(1) %g87 unordered, align 8
  %v88 = add i64 %x, 88
  %g88 = getelementptr i8, ptr addrspace(1) %src, i64 720
  store atomic i64 %v88, ptr addrspace(1) %g88 unordered, align 8
  %v89 = add i64 %x, 89
  %g89 = getelementptr i8, ptr addrspace(1) %src, i64 728
  store atomic i64 %v89, ptr addrspace(1) %g89 unordered, align 8
  %v90 = add i64 %x, 90
  %g90 = getelementptr i8, ptr addrspace(1) %src, i64 736
  store atomic i64 %v90, ptr addrspace(1) %g90 unordered, align 8
  %v91 = add i64 %x, 91
  %g91 = getelementptr i8, ptr addrspace(1) %src, i64 744
  store atomic i64 %v91, ptr addrspace(1) %g91 unordered, align 8
  %v92 = add i64 %x, 92
  %g92 = getelementptr i8, ptr addrspace(1) %src, i64 752
  store atomic i64 %v92, ptr addrspace(1) %g92 unordered, align 8
  %v93 = add i64 %x, 93
  %g93 = getelementptr i8, ptr addrspace(1) %src, i64 760
  store atomic i64 %v93, ptr addrspace(1) %g93 unordered, align 8
  %v94 = add i64 %x, 94
  %g94 = getelementptr i8, ptr addrspace(1) %src, i64 768
  store atomic i64 %v94, ptr addrspace(1) %g94 unordered, align 8
  %v95 = add i64 %x, 95
  %g95 = getelementptr i8, ptr addrspace(1) %src, i64 776
  store atomic i64 %v95, ptr addrspace(1) %g95 unordered, align 8
  %v96 = add i64 %x, 96
  %g96 = getelementptr i8, ptr addrspace(1) %src, i64 784
  store atomic i64 %v96, ptr addrspace(1) %g96 unordered, align 8
  %v97 = add i64 %x, 97
  %g97 = getelementptr i8, ptr addrspace(1) %src, i64 792
  store atomic i64 %v97, ptr addrspace(1) %g97 unordered, align 8
  %v98 = add i64 %x, 98
  %g98 = getelementptr i8, ptr addrspace(1) %src, i64 800
  store atomic i64 %v98, ptr addrspace(1) %g98 unordered, align 8
  %v99 = add i64 %x, 99
  %g99 = getelementptr i8, ptr addrspace(1) %src, i64 808
  store atomic i64 %v99, ptr addrspace(1) %g99 unordered, align 8
  %v100 = add i64 %x, 100
  %g100 = getelementptr i8, ptr addrspace(1) %src, i64 816
  store atomic i64 %v100, ptr addrspace(1) %g100 unordered, align 8
  %v101 = add i64 %x, 101
  %g101 = getelementptr i8, ptr addrspace(1) %src, i64 824
  store atomic i64 %v101, ptr addrspace(1) %g101 unordered, align 8
  %v102 = add i64 %x, 102
  %g102 = getelementptr i8, ptr addrspace(1) %src, i64 832
  store atomic i64 %v102, ptr addrspace(1) %g102 unordered, align 8
  %v103 = add i64 %x, 103
  %g103 = getelementptr i8, ptr addrspace(1) %src, i64 840
  store atomic i64 %v103, ptr addrspace(1) %g103 unordered, align 8
  %v104 = add i64 %x, 104
  %g104 = getelementptr i8, ptr addrspace(1) %src, i64 848
  store atomic i64 %v104, ptr addrspace(1) %g104 unordered, align 8
  %v105 = add i64 %x, 105
  %g105 = getelementptr i8, ptr addrspace(1) %src, i64 856
  store atomic i64 %v105, ptr addrspace(1) %g105 unordered, align 8
  %v106 = add i64 %x, 106
  %g106 = getelementptr i8, ptr addrspace(1) %src, i64 864
  store atomic i64 %v106, ptr addrspace(1) %g106 unordered, align 8
  %v107 = add i64 %x, 107
  %g107 = getelementptr i8, ptr addrspace(1) %src, i64 872
  store atomic i64 %v107, ptr addrspace(1) %g107 unordered, align 8
  %v108 = add i64 %x, 108
  %g108 = getelementptr i8, ptr addrspace(1) %src, i64 880
  store atomic i64 %v108, ptr addrspace(1) %g108 unordered, align 8
  %v109 = add i64 %x, 109
  %g109 = getelementptr i8, ptr addrspace(1) %src, i64 888
  store atomic i64 %v109, ptr addrspace(1) %g109 unordered, align 8
  %v110 = add i64 %x, 110
  %g110 = getelementptr i8, ptr addrspace(1) %src, i64 896
  store atomic i64 %v110, ptr addrspace(1) %g110 unordered, align 8
  %v111 = add i64 %x, 111
  %g111 = getelementptr i8, ptr addrspace(1) %src, i64 904
  store atomic i64 %v111, ptr addrspace(1) %g111 unordered, align 8
  %v112 = add i64 %x, 112
  %g112 = getelementptr i8, ptr addrspace(1) %src, i64 912
  store atomic i64 %v112, ptr addrspace(1) %g112 unordered, align 8
  %v113 = add i64 %x, 113
  %g113 = getelementptr i8, ptr addrspace(1) %src, i64 920
  store atomic i64 %v113, ptr addrspace(1) %g113 unordered, align 8
  %v114 = add i64 %x, 114
  %g114 = getelementptr i8, ptr addrspace(1) %src, i64 928
  store atomic i64 %v114, ptr addrspace(1) %g114 unordered, align 8
  %v115 = add i64 %x, 115
  %g115 = getelementptr i8, ptr addrspace(1) %src, i64 936
  store atomic i64 %v115, ptr addrspace(1) %g115 unordered, align 8
  %v116 = add i64 %x, 116
  %g116 = getelementptr i8, ptr addrspace(1) %src, i64 944
  store atomic i64 %v116, ptr addrspace(1) %g116 unordered, align 8
  %v117 = add i64 %x, 117
  %g117 = getelementptr i8, ptr addrspace(1) %src, i64 952
  store atomic i64 %v117, ptr addrspace(1) %g117 unordered, align 8
  %v118 = add i64 %x, 118
  %g118 = getelementptr i8, ptr addrspace(1) %src, i64 960
  store atomic i64 %v118, ptr addrspace(1) %g118 unordered, align 8
  %v119 = add i64 %x, 119
  %g119 = getelementptr i8, ptr addrspace(1) %src, i64 968
  store atomic i64 %v119, ptr addrspace(1) %g119 unordered, align 8
  %v120 = add i64 %x, 120
  %g120 = getelementptr i8, ptr addrspace(1) %src, i64 976
  store atomic i64 %v120, ptr addrspace(1) %g120 unordered, align 8
  %v121 = add i64 %x, 121
  %g121 = getelementptr i8, ptr addrspace(1) %src, i64 984
  store atomic i64 %v121, ptr addrspace(1) %g121 unordered, align 8
  %v122 = add i64 %x, 122
  %g122 = getelementptr i8, ptr addrspace(1) %src, i64 992
  store atomic i64 %v122, ptr addrspace(1) %g122 unordered, align 8
  %v123 = add i64 %x, 123
  %g123 = getelementptr i8, ptr addrspace(1) %src, i64 1000
  store atomic i64 %v123, ptr addrspace(1) %g123 unordered, align 8
  %v124 = add i64 %x, 124
  %g124 = getelementptr i8, ptr addrspace(1) %src, i64 1008
  store atomic i64 %v124, ptr addrspace(1) %g124 unordered, align 8
  %v125 = add i64 %x, 125
  %g125 = getelementptr i8, ptr addrspace(1) %src, i64 1016
  store atomic i64 %v125, ptr addrspace(1) %g125 unordered, align 8
  %v126 = add i64 %x, 126
  %g126 = getelementptr i8, ptr addrspace(1) %src, i64 1024
  store atomic i64 %v126, ptr addrspace(1) %g126 unordered, align 8
  %v127 = add i64 %x, 127
  %g127 = getelementptr i8, ptr addrspace(1) %src, i64 1032
  store atomic i64 %v127, ptr addrspace(1) %g127 unordered, align 8
  call hotspotcc void @jeandle.unsafe_copy_memory(ptr addrspace(1) %src, i64 16, ptr addrspace(1) %dst, i64 17, i64 1016, i1 false, i1 false)
  %q0 = getelementptr i8, ptr addrspace(1) %dst, i64 16
  %l0 = load i64, ptr addrspace(1) %q0, align 8
  %w1 = and i64 %l0, 255
  %c1 = icmp eq i64 %w1, 0
  %s2 = lshr i64 %l0, 8
  %w2 = and i64 %s2, 255
  %k2 = and i64 %v0, 255
  %c2 = icmp eq i64 %w2, %k2
  %s3 = lshr i64 %l0, 56
  %w3 = and i64 %s3, 255
  %t3 = lshr i64 %v0, 48
  %k3 = and i64 %t3, 255
  %c3 = icmp eq i64 %w3, %k3
  %o4 = and i1 %c1, %c2
  %o5 = and i1 %o4, %c3
  %q6 = getelementptr i8, ptr addrspace(1) %dst, i64 528
  %l6 = load i64, ptr addrspace(1) %q6, align 8
  %w7 = and i64 %l6, 255
  %t7 = lshr i64 %v63, 56
  %k7 = and i64 %t7, 255
  %c7 = icmp eq i64 %w7, %k7
  %s8 = lshr i64 %l6, 8
  %w8 = and i64 %s8, 255
  %k8 = and i64 %v64, 255
  %c8 = icmp eq i64 %w8, %k8
  %s9 = lshr i64 %l6, 56
  %w9 = and i64 %s9, 255
  %t9 = lshr i64 %v64, 48
  %k9 = and i64 %t9, 255
  %c9 = icmp eq i64 %w9, %k9
  %o10 = and i1 %o5, %c7
  %o11 = and i1 %o10, %c8
  %o12 = and i1 %o11, %c9
  %q13 = getelementptr i8, ptr addrspace(1) %dst, i64 1032
  %l13 = load i64, ptr addrspace(1) %q13, align 8
  %w14 = and i64 %l13, 255
  %t14 = lshr i64 %v126, 56
  %k14 = and i64 %t14, 255
  %c14 = icmp eq i64 %w14, %k14
  %s15 = lshr i64 %l13, 8
  %w15 = and i64 %s15, 255
  %c15 = icmp eq i64 %w15, 0
  %s16 = lshr i64 %l13, 56
  %w16 = and i64 %s16, 255
  %c16 = icmp eq i64 %w16, 0
  %o17 = and i1 %o12, %c14
  %o18 = and i1 %o17, %c15
  %o19 = and i1 %o18, %c16
  %r = select i1 %o19, i64 99, i64 -1
  ret i64 %r
}
