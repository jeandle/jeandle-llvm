; RUN: opt -S -verify-each -passes='java-operation-lower<phase=1>,instcombine' %s | FileCheck %s
;
; The VM publishes a typed leaf entry only after installing its code. Keep
; short constants inline and retain the template fallback for old recordings.
define private hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 %start, i32 %len, i32 %seed, i32 %kind) #0 {
  %r = add i32 %seed, %len
  ret i32 %r
}

define i32 @dynamic(ptr addrspace(1) %a, i32 %start, i32 %len, i32 %seed) {
; CHECK-LABEL: define i32 @dynamic(
; CHECK: [[R:%.*]] = call hotspotcc i32 @jeandle_hashcode_byte(ptr addrspace(1) %a, i32 %start, i32 %len, i32 %seed)
; CHECK-NEXT: ret i32 [[R]]
  %r = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 %start, i32 %len, i32 %seed, i32 8)
  ret i32 %r
}

define i32 @discard(ptr addrspace(1) %a, i32 %len) {
; CHECK-LABEL: define i32 @discard(
; CHECK-NEXT: ret i32 %len
  %r = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 0, i32 %len, i32 1, i32 8)
  ret i32 %len
}

define i32 @short(ptr addrspace(1) %a, i32 %seed) {
; CHECK-LABEL: define i32 @short(
; CHECK: add i32 %seed, 64
  %r = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 0, i32 64, i32 %seed, i32 8)
  ret i32 %r
}

define i32 @large(ptr addrspace(1) %a, i32 %seed) {
; CHECK-LABEL: define i32 @large(
; CHECK: call hotspotcc i32 @jeandle_hashcode_byte(ptr addrspace(1) %a, i32 3, i32 65, i32 %seed)
  %r = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 3, i32 65, i32 %seed, i32 8)
  ret i32 %r
}

define i32 @missing(ptr addrspace(1) %a, i32 %len, i32 %seed) {
; CHECK-LABEL: define i32 @missing(
; CHECK: add i32 %seed, %len
  %r = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 0, i32 %len, i32 %seed, i32 4)
  ret i32 %r
}

define i32 @twice(ptr addrspace(1) %a, i32 %len, i32 %seed) {
; CHECK-LABEL: define i32 @twice(
; CHECK: [[FIRST:%.*]] = call hotspotcc i32 @jeandle_hashcode_byte(ptr addrspace(1) %a, i32 0, i32 %len, i32 %seed)
; CHECK-NEXT: call hotspotcc i32 @jeandle_hashcode_byte(ptr addrspace(1) %a, i32 1, i32 %len, i32 [[FIRST]])
  %first = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 0, i32 %len, i32 %seed, i32 8)
  %last = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 1, i32 %len, i32 %first, i32 8)
  ret i32 %last
}

define i32 @bundled(ptr addrspace(1) %a, i32 %len, i32 %seed) {
; CHECK-LABEL: define i32 @bundled(
; CHECK: add i32 %seed, %len
  %r = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 0, i32 %len, i32 %seed, i32 8) [ "deopt"(i32 1) ]
  ret i32 %r
}

; A declaration that may unwind does not satisfy the leaf kernel ABI.
declare hotspotcc i32 @incompatible(ptr addrspace(1), i32, i32, i32) "gc-leaf-function"
define i32 @collision(ptr addrspace(1) %a, i32 %len, i32 %seed) {
; CHECK-LABEL: define i32 @collision(
; CHECK: add i32 %seed, %len
  %r = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 0, i32 %len, i32 %seed, i32 9)
  ret i32 %r
}

define i32 @bounded(ptr addrspace(1) %a, i32 %len, i32 %seed) {
; CHECK-LABEL: define i32 @bounded(
; CHECK: add i32 %seed, %n
  %n = and i32 %len, 7
  %r = call hotspotcc i32 @jeandle.vectorized_hashcode(ptr addrspace(1) %a, i32 0, i32 %n, i32 %seed, i32 8)
  ret i32 %r
}

; CHECK: declare hotspotcc i32 @jeandle_hashcode_byte(ptr addrspace(1) readonly captures(none), i32, i32, i32) #[[LEAF:[0-9]+]]
; CHECK: attributes #[[LEAF]] = { {{.*}}nounwind{{.*}}willreturn{{.*}}memory(argmem: read){{.*}}"gc-leaf-function"
attributes #0 = { noinline optnone nounwind "gc-leaf-function" "lower-phase"="1" "jeandle.hashcode-stub.8"="jeandle_hashcode_byte" "jeandle.hashcode-stub.9"="incompatible" }
