; RUN: opt -S -passes=character-intrinsic-lowering -verify-each %s | FileCheck %s
; Both bounded loops and the tail share the per-function expansion budget.
target datalayout = "e-p:64:64-p1:64:64"
declare hotspotcc i32 @jeandle.encode_array(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1, i1)
; CHECK-LABEL: @many_prefixes(
; CHECK: [[MEDIUM_OFFSET:%.*]] = sub i32 %n, 8
; CHECK: icmp ule i32 [[MEDIUM_OFFSET]], 8
; CHECK: icmp ult i32 %n, 8
; CHECK: load atomic i16
; CHECK: icmp ult i32 {{.*}}, %n
; CHECK: icmp sgt i32 %n, 16
; CHECK-NOT: select
; CHECK: load atomic i16
; CHECK: %r63 = call hotspotcc i32 @jeandle.encode_array({{.*}}), !jeandle.character.short-prefix
; CHECK-NEXT: ret i32 %r63
define i32 @many_prefixes(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp, i32 %dp, i32 %n) {
  %r0 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r1 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r2 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r3 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r4 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r5 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r6 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r7 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r8 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r9 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r10 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r11 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r12 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r13 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r14 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r15 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r16 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r17 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r18 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r19 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r20 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r21 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r22 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r23 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r24 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r25 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r26 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r27 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r28 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r29 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r30 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r31 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r32 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r33 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r34 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r35 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r36 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r37 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r38 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r39 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r40 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r41 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r42 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r43 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r44 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r45 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r46 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r47 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r48 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r49 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r50 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r51 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r52 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r53 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r54 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r55 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r56 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r57 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r58 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r59 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r60 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r61 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r62 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %r63 = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  ret i32 %r63
}
!0 = !{}
