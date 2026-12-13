; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog %s | FileCheck %s

; A mismatch in the first i16 must mask a possibly poison third byte.
target datalayout = "e-p:64:64-p1:64:64"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)

; CHECK-LABEL: @both_virtual(
; CHECK-NOT: @jeandle.memcmp
; CHECK: select i1 %{{[^,]+}}, i1 %{{[^,]+}}, i1 false
define i32 @both_virtual(i8 noundef %x, i8 %tail, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %t = getelementptr i8, ptr addrspace(1) %a, i64 18
  store i8 %x, ptr addrspace(1) %p
  store i8 %tail, ptr addrspace(1) %t
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false)
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 3)
  ret i32 %r
}

; CHECK-LABEL: @real_operand(
; CHECK-NOT: @jeandle.memcmp
; CHECK: select i1 %{{[^,]+}}, i1 %{{[^,]+}}, i1 false
define i32 @real_operand(i8 noundef %x, i8 %tail, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %t = getelementptr i8, ptr addrspace(1) %a, i64 18
  store i8 %x, ptr addrspace(1) %p
  store i8 %tail, ptr addrspace(1) %t
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 3)
  ret i32 %r
}

; Every word of a long window after the first is read through the running
; result, so a mismatch leaves the remaining loads on the first word's address.
; CHECK-LABEL: @long_real_operand(
; CHECK-NOT: @jeandle.memcmp
; CHECK: load i64, ptr addrspace(1) %real
; CHECK-COUNT-2: select i1 %{{[^,]+}}, ptr addrspace(1) %{{[^,]+}}, ptr addrspace(1) %real
; CHECK-NEXT: load i64
; CHECK-NOT: load
; CHECK: ret i32
define i32 @long_real_operand(i8 noundef %x, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 20, i32 40, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i8 %x, ptr addrspace(1) %p
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 17)
  ret i32 %r
}

; A defined byte in a packed vector remains readable when other lanes are poison.
; CHECK-LABEL: @packed_lane(
; CHECK: freeze <4 x i8> %packed
; CHECK-NOT: @jeandle.memcmp
; CHECK: ret i32
define i32 @packed_lane(i8 noundef %x, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 4, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %packed = insertelement <4 x i8> poison, i8 %x, i32 0
  store <4 x i8> %packed, ptr addrspace(1) %p, align 4
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 1)
  ret i32 %r
}

!java-method-compilation = !{}

; A checked Arrays.equals call can read its entire payload even after a
; mismatch. A call-site proof must not change the unmarked calls above.
; CHECK-LABEL: @checked_real_first(
; CHECK-NOT: @jeandle.new_array
; CHECK: load i64, ptr addrspace(1) %real, align 1
; CHECK: %[[NEXT:.*]] = getelementptr i8, ptr addrspace(1) %real, i64 8
; CHECK-NOT: select
; CHECK: load i64, ptr addrspace(1) %[[NEXT]], align 1
; CHECK: %[[TAIL:.*]] = getelementptr i8, ptr addrspace(1) %real, i64 16
; CHECK-NOT: select
; CHECK: [[V:%.*]] = load i8, ptr addrspace(1) %[[TAIL]], align 1
; CHECK: [[CMP:%.*]] = icmp eq i8 %x, [[V]]
; CHECK: [[SAFE:%.*]] = freeze i1 [[CMP]]
; CHECK: [[WORDS:%.*]] = and i1
; CHECK: and i1 [[WORDS]], [[SAFE]]
; CHECK-NOT: select
; CHECK-NOT: @jeandle.memcmp
; CHECK: ret i32
define i32 @checked_real_first(i8 %x, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 17, i32 40, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %last = getelementptr i8, ptr addrspace(1) %a, i64 32
  store i8 %x, ptr addrspace(1) %last
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %real, ptr addrspace(1) %p, i64 17) "jeandle.memcmp.validated"
  ret i32 %r
}

; Splitting one packed source into many cells must preserve a single
; choice of defined vector lanes and share the conversion to integer bits.
; CHECK-LABEL: @packed_window(
; CHECK: freeze <4 x i8> %packed
; CHECK: bitcast <4 x i8> %{{.*}} to i32
; CHECK-NOT: freeze <4 x i8>
; CHECK-NOT: bitcast <4 x i8>
; CHECK-NOT: @jeandle.memcmp
; CHECK: ret i32
define i32 @packed_window(<4 x i8> %packed, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 8, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store <4 x i8> %packed, ptr addrspace(1) %p, align 4
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 8)
  ret i32 %r
}

; Equal-width stores stay intact. A validated span is readable, but the
; final byte may be poison. Isolate its comparison before the reduction so
; a mismatch in either earlier word still forces false.
; CHECK-LABEL: @words_with_tail(
; CHECK-NOT: trunc
; CHECK: [[LO:%.*]] = icmp eq i64 %x, %u
; CHECK: [[HI:%.*]] = icmp eq i64 %y, %v
; CHECK: [[TAIL:%.*]] = icmp eq i8 %tail, 0
; CHECK: [[SAFE:%.*]] = freeze i1 [[TAIL]]
; CHECK: [[WORDS:%.*]] = and i1 [[LO]], [[HI]]
; CHECK: and i1 [[WORDS]], [[SAFE]]
; CHECK-NOT: @jeandle.memcmp
; CHECK: ret i32
define i32 @words_with_tail(i64 noundef %x, i64 noundef %y, i64 noundef %u, i64 noundef %v, i8 %tail) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 17, i32 40, i32 16, i32 100, i1 false, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 17, i32 40, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  %p1 = getelementptr i8, ptr addrspace(1) %a, i64 24
  %q1 = getelementptr i8, ptr addrspace(1) %b, i64 24
  %t = getelementptr i8, ptr addrspace(1) %a, i64 32
  store i64 %x, ptr addrspace(1) %p
  store i64 %y, ptr addrspace(1) %p1
  store i8 %tail, ptr addrspace(1) %t
  store i64 %u, ptr addrspace(1) %q
  store i64 %v, ptr addrspace(1) %q1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 17) "jeandle.memcmp.validated"
  ret i32 %r
}

; A field on one side can span several independent fields on the other.
; CHECK-LABEL: @split_word(
; CHECK: trunc i32 %x to i16
; CHECK: icmp eq i16 %{{.*}}, %lo
; CHECK: lshr i32 %x, 16
; CHECK: icmp eq i16 %{{.*}}, %hi
; CHECK: and i1
; CHECK-NOT: @jeandle.memcmp
; CHECK: ret i32
define i32 @split_word(i32 noundef %x, i16 noundef %lo, i16 noundef %hi) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 4, i32 24, i32 16, i32 100, i1 false, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10002 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  %q1 = getelementptr i8, ptr addrspace(1) %b, i64 18
  store i32 %x, ptr addrspace(1) %p
  store i16 %lo, ptr addrspace(1) %q
  store i16 %hi, ptr addrspace(1) %q1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 4)
  ret i32 %r
}

; Reused lanes form a contiguous repeated vector, even if some lanes may
; be poison. A different defined lane must still determine inequality.
; CHECK-LABEL: @repeated_pattern(
; CHECK-NOT: @jeandle.new_array
; CHECK: freeze i8 %y
; CHECK: insertelement <2 x i16> poison, i16
; CHECK: shufflevector <2 x i16> {{.*}}, <2 x i16> poison, <2 x i32> zeroinitializer
; CHECK: bitcast <2 x i16> {{.*}} to <4 x i8>
; CHECK: load <4 x i8>, ptr addrspace(1) %real, align 1
; CHECK: icmp eq <4 x i8>
; CHECK: freeze <4 x i1>
; CHECK-NOT: @jeandle.memcmp
; CHECK: ret i32
define i32 @repeated_pattern(i8 noundef %x, i8 %y, ptr addrspace(1) %real) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 4, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %a, i64 17
  %r = getelementptr i8, ptr addrspace(1) %a, i64 18
  %s = getelementptr i8, ptr addrspace(1) %a, i64 19
  store i8 %x, ptr addrspace(1) %p
  store i8 %y, ptr addrspace(1) %q
  store i8 %x, ptr addrspace(1) %r
  store i8 %y, ptr addrspace(1) %s
  %result = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %real, ptr addrspace(1) %p, i64 4) "jeandle.memcmp.validated"
  ret i32 %result
}
