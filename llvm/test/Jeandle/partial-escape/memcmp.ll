; RUN: opt -S -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog -verify-each %s | FileCheck %s --check-prefixes=CHECK,LE
; RUN: sed 's/e-p:64/E-p:64/' %s | opt -S -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/../string-intrinsics/Inputs/layout.cblog -verify-each | FileCheck %s --check-prefixes=CHECK,BE

target datalayout = "e-p:64:64-p1:64:64"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)
declare i32 @jeandle.string_equals(ptr addrspace(1), ptr addrspace(1), i32)
declare i32 @__gxx_personality_v0(...)
declare hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1), ptr) nounwind
declare hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1), ptr) nounwind

; CHECK-LABEL: @zero(
; CHECK-NOT: call
; CHECK-NOT: invoke
; CHECK: ret i32 0
define i32 @zero(ptr addrspace(1) %real, i64 %off) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 0, i32 16, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 %off
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %real, ptr addrspace(1) %p, i64 0)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @symbolic(
; CHECK-NOT: call
; CHECK-NOT: invoke
; CHECK: icmp ne i8 %x, %y
; CHECK: ret i32
define i32 @symbolic(i8 noundef %x, i8 noundef %y) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false) to label %next unwind label %u
next:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 17
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  store atomic i8 %x, ptr addrspace(1) %p unordered, align 1
  store atomic i8 %y, ptr addrspace(1) %q unordered, align 1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 2)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @packed_char_subwindow(
; CHECK-NOT: call
; CHECK-NOT: invoke
; LE: icmp ugt i16 %word, 255
; BE: trunc i16 %word to i8
; CHECK: ret i32
define i32 @packed_char_subwindow(i16 noundef %word) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10002 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false) to label %next unwind label %u
next:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %hi = getelementptr i8, ptr addrspace(1) %a, i64 17
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  store atomic i16 %word, ptr addrspace(1) %p unordered, align 2
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %hi, ptr addrspace(1) %q, i64 1)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @mismatch_last(
; CHECK-NOT: call
; CHECK-NOT: invoke
; CHECK: ret i32 0
define i32 @mismatch_last(i8 noundef %x, i8 noundef %y) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false) to label %next unwind label %u
next:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %p1 = getelementptr i8, ptr addrspace(1) %a, i64 17
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  store atomic i8 %x, ptr addrspace(1) %p unordered, align 1
  store atomic i8 %y, ptr addrspace(1) %q unordered, align 1
  store atomic i8 42, ptr addrspace(1) %p1 unordered, align 1
  %r = call i32 @jeandle.string_equals(ptr addrspace(1) %a, ptr addrspace(1) %b, i32 2)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @single_virtual(
; CHECK-NOT: call
; CHECK-NOT: invoke
; CHECK: load i16, ptr addrspace(1)
; CHECK: load i16, ptr addrspace(1)
; CHECK: ret i32
define i32 @single_virtual(ptr addrspace(1) %real, i8 noundef %x) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 3, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store atomic i8 %x, ptr addrspace(1) %p unordered, align 1
  %q = getelementptr i8, ptr addrspace(1) %real, i64 19
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %q, ptr addrspace(1) %p, i64 3)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @header(
; CHECK: @jeandle.new_array
; CHECK: @jeandle.memcmp
; CHECK: ret i32
define i32 @header(ptr addrspace(1) %real) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 15
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 1)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @past_end(
; CHECK: @jeandle.new_array
; CHECK: @jeandle.memcmp
; CHECK: ret i32
define i32 @past_end(ptr addrspace(1) %real) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 17
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 2)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @dynamic(
; CHECK: @jeandle.new_array
; CHECK: @jeandle.memcmp
; CHECK: ret i32
define i32 @dynamic(ptr addrspace(1) %real, i64 %n) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 %n)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; A 17-byte window: whole words at 0 and 8, then the last word ending at the
; end of the window.
; CHECK-LABEL: @wide_window(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.memcmp(
; CHECK-COUNT-2: load i64
; CHECK-NOT: load
; CHECK: {{[^0-9]}}i64 9{{(,|$)}}
; CHECK: load i64
; CHECK-NOT: load
; CHECK: ret i32 %
define i32 @wide_window(ptr addrspace(1) %real) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 20, i32 40, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 17)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; A packed store and an adjacent default byte on the other side differ at
; one position regardless of endianness or the unknown first pair.
; CHECK-LABEL: @different_after_symbolic(
; CHECK-NOT: call
; CHECK-NOT: invoke
; CHECK: ret i32 1
define i32 @different_after_symbolic(i8 noundef %x, i8 noundef %y) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 4, i32 24, i32 16, i32 100, i1 false, i1 false) to label %next unwind label %u
next:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 4, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %b, i64 16
  %tail = getelementptr i8, ptr addrspace(1) %a, i64 18
  store atomic i8 %x, ptr addrspace(1) %p unordered, align 1
  store atomic i8 %y, ptr addrspace(1) %q unordered, align 1
  store atomic i16 257, ptr addrspace(1) %tail unordered, align 2
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 4)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: @unknown_start(
; CHECK: @jeandle.new_array
; CHECK: @jeandle.memcmp
; CHECK: ret i32
define i32 @unknown_start(ptr addrspace(1) %real, i64 %off) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 %off
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %real, i64 1)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; A revoked virtual owner must restore the original load of the real array.
; A later publication or a new read cannot replace the original result.
; CHECK-LABEL: @revoked_owner(
; CHECK: @jeandle.new_array
; CHECK: store atomic i8 %x
; CHECK-NOT: load i8
; CHECK: %r = call hotspotcc i32 @jeandle.memcmp
; CHECK: @jeandle.monitorexit_with_lightweight_lock
; CHECK: ret i32 %r
define i32 @revoked_owner(ptr addrspace(1) %real, i8 noundef %x, ptr %lock) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 1, i32 24, i32 16, i32 100, i1 false, i1 false) to label %work unwind label %u
work:
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  %q = getelementptr i8, ptr addrspace(1) %real, i64 16
  store atomic i8 %x, ptr addrspace(1) %p unordered, align 1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 1)
  call hotspotcc void @jeandle.monitorenter_with_lightweight_lock(ptr addrspace(1) %real, ptr %lock)
  call hotspotcc void @jeandle.monitorexit_with_lightweight_lock(ptr addrspace(1) %a, ptr %lock)
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

!java-method-compilation = !{}
