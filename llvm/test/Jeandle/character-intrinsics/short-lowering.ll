; RUN: opt -S -passes='character-intrinsic-lowering,instcombine,simplifycfg' -verify-each %s | FileCheck %s

; RUN: opt -S -passes=character-intrinsic-specialization -verify-each %s | FileCheck %s --check-prefix=EARLY
; EARLY-LABEL: @native_word(
; EARLY: load atomic i16
; EARLY-LABEL: @dynamic_scan(
; EARLY: call hotspotcc i32 @jeandle.count_positives

target datalayout = "e-p:64:64-p1:64:64"
@arrayOopDesc.base_offset_in_bytes.byte = constant i32 24
@arrayOopDesc.base_offset_in_bytes.char = constant i32 32

declare hotspotcc i32 @jeandle.encode_array(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.count_positives(ptr addrspace(1), i32, i32)

; The byte-source JavaOp reads native UTF16 code units, as string_getchar does.
; CHECK-LABEL: @native_word(
; CHECK: load atomic i16, {{.*}} unordered, align 2
; CHECK: icmp ugt i16 {{.*}}, 255
; CHECK: store atomic i8
; CHECK-NOT: call
; CHECK: ret i32
define i32 @native_word(ptr addrspace(1) %src, ptr addrspace(1) %dst) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 1, ptr addrspace(1) %dst, i32 2, i32 1, i1 true, i1 false)
  ret i32 %r
}

; CHECK-LABEL: @dynamic_scan(
; CHECK: icmp ult i32 %n, 3
; CHECK: br i1
; CHECK: [[EMPTY:%.*]] = icmp eq i32 %n, 0
; CHECK-NEXT: br i1 [[EMPTY]], label %character.done, label %character.loop
; CHECK: load atomic i8
; CHECK: icmp slt i8
; CHECK: [[NEXT:%.*]] = add i32 %character.index, 1
; CHECK: icmp ult i32 [[NEXT]], %n
; CHECK: call hotspotcc i32 @jeandle.count_positives
; CHECK: phi i32 {{.*}}[ 0, %character.short ]{{.*}}[ %n, %character.valid ]
; CHECK: ret i32
define i32 @dynamic_scan(ptr addrspace(1) %src, i32 %n) {
  %r = call hotspotcc i32 @jeandle.count_positives(ptr addrspace(1) %src, i32 1, i32 %n)
  ret i32 %r
}

; CHECK-LABEL: @dynamic_encode(
; CHECK: icmp ult i32 %n, 8
; CHECK: br i1
; CHECK: [[EMPTY:%.*]] = icmp eq i32 %n, 0
; CHECK-NEXT: br i1 [[EMPTY]], label %character.done, label %character.loop
; CHECK: load atomic i16
; CHECK: icmp ugt i16 {{.*}}, 127
; CHECK: store atomic i8
; CHECK: call hotspotcc i32 @jeandle.encode_array
; CHECK: phi i32 {{.*}}[ 0, %character.short ]{{.*}}[ %n, %character.valid ]
; CHECK: ret i32
define i32 @dynamic_encode(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %n) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 2, ptr addrspace(1) %dst, i32 1, i32 %n, i1 false, i1 true)
  ret i32 %r
}

; CHECK-LABEL: @empty(
; CHECK-NOT: load
; CHECK-NOT: store
; CHECK-NOT: call
; CHECK: ret i32 0
define i32 @empty(ptr addrspace(1) %src, ptr addrspace(1) %dst) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 0, i1 true, i1 false)
  ret i32 %r
}

; CHECK-LABEL: @negative(
; CHECK: call hotspotcc i32 @jeandle.count_positives
; CHECK-NOT: load
; CHECK: ret i32
define i32 @negative(ptr addrspace(1) %src) {
  %r = call hotspotcc i32 @jeandle.count_positives(ptr addrspace(1) %src, i32 0, i32 -1)
  ret i32 %r
}

; CHECK-LABEL: @bundled(
; CHECK-NOT: load
; CHECK: call hotspotcc i32 @jeandle.count_positives{{.*}}[ "deopt"(i32 7) ]
; CHECK: ret i32
define i32 @bundled(ptr addrspace(1) %src, i32 %n) {
  %r = call hotspotcc i32 @jeandle.count_positives(ptr addrspace(1) %src, i32 0, i32 %n) [ "deopt"(i32 7) ]
  ret i32 %r
}

; CHECK-LABEL: @musttail(
; CHECK-NOT: load
; CHECK: musttail call hotspotcc i32 @jeandle.count_positives
; CHECK: ret i32
define hotspotcc i32 @musttail(ptr addrspace(1) %src, i32 %off, i32 %n) {
  %r = musttail call hotspotcc i32 @jeandle.count_positives(ptr addrspace(1) %src, i32 %off, i32 %n)
  ret i32 %r
}

; Planned calls can depend on earlier results. Their scalar and native values
; must meet in a PHI before either becomes the next operation's count.
; CHECK-LABEL: @dependent_calls(
; CHECK: icmp ult i32 %n, 3
; CHECK: [[FIRST:%character.result[^ ]*]] = phi i32
; CHECK: icmp ult i32 [[FIRST]], 8
; CHECK: load atomic i16
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}i32 [[FIRST]],
; CHECK: ret i32
define i32 @dependent_calls(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %n) {
  %a = call hotspotcc i32 @jeandle.count_positives(ptr addrspace(1) %src, i32 0, i32 %n)
  %b = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 0, i32 %a, i1 true, i1 false)
  ret i32 %b
}

declare i32 @personality(...)
; The JavaOp contract places Java exceptions in the frontend guards. Removing
; its invoke must also remove the dead unwind predecessor and landingpad.
; CHECK-LABEL: @invoke_dynamic(
; CHECK-NOT: invoke
; CHECK: icmp ult i32 %n, 3
; CHECK: load atomic i8
; CHECK: call hotspotcc i32 @jeandle.count_positives
; CHECK-NOT: landingpad
; CHECK: ret i32
define i32 @invoke_dynamic(ptr addrspace(1) %src, i32 %n) personality ptr @personality {
entry:
  %a = invoke hotspotcc i32 @jeandle.count_positives(ptr addrspace(1) %src, i32 0, i32 %n) to label %normal unwind label %unwind
normal:
  ret i32 %a
unwind:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; Variable offsets keep the native path instead of duplicating address/control
; work for a short path that may not be used.
; CHECK-LABEL: @variable_offsets(
; CHECK-NOT: load
; CHECK-NOT: icmp
; CHECK: call hotspotcc i32 @jeandle.encode_array
; CHECK: ret i32
define i32 @variable_offsets(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp, i32 %dp, i32 %n) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 true, i1 false)
  ret i32 %r
}

; CHECK-LABEL: @variable_destination_offset(
; CHECK-NOT: load
; CHECK-NOT: icmp
; CHECK: call hotspotcc i32 @jeandle.encode_array
; CHECK: ret i32
define i32 @variable_destination_offset(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %dp, i32 %n) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 0, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 true, i1 false)
  ret i32 %r
}

; Contextual constants must be substituted before cloning the short and native
; paths, while the unknown count is preserved on both paths.
; CHECK-LABEL: @contextual_offsets(
; CHECK: icmp ult i32 %n, 8
; CHECK: load atomic i16
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}i32 0, {{.*}}i32 1, i32 %n,
; CHECK: ret i32
define i32 @contextual_offsets(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp, i32 %dp, i32 %n) {
entry:
  %s = icmp eq i32 %sp, 0
  br i1 %s, label %source, label %exit
source:
  %d = icmp eq i32 %dp, 1
  br i1 %d, label %encode, label %exit
encode:
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 true, i1 false)
  ret i32 %r
exit:
  ret i32 -1
}

; CHECK-LABEL: @variable_scan_offset(
; CHECK-NOT: load
; CHECK-NOT: icmp
; CHECK: call hotspotcc i32 @jeandle.count_positives
; CHECK: ret i32
define i32 @variable_scan_offset(ptr addrspace(1) %src, i32 %off, i32 %n) {
  %r = call hotspotcc i32 @jeandle.count_positives(ptr addrspace(1) %src, i32 %off, i32 %n)
  ret i32 %r
}
