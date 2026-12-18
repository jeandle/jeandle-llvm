; RUN: opt -S -passes=character-intrinsic-lowering -verify-each %s | FileCheck %s
; RUN: opt -S -passes='character-intrinsic-lowering,character-intrinsic-lowering' -verify-each %s | FileCheck %s --check-prefix=REPEAT
; RUN: opt -S -passes=character-intrinsic-specialization -verify-each %s | FileCheck %s --check-prefix=EARLY
; RUN: sed 's/e-p:64/E-p:64/' %s | opt -S -passes=character-intrinsic-lowering -verify-each | FileCheck %s
;
; Profile hints are consumed after inlining. Tiny dynamic inputs use a
; bounded scalar loop; medium inputs retain the original native operands.
; Long inputs expose eight characters before a separate native bulk tail.
target datalayout = "e-p:64:64-p1:64:64"
declare hotspotcc i32 @jeandle.encode_array(ptr addrspace(1), i32, ptr addrspace(1), i32, i32, i1, i1)
declare i32 @personality(...)

; CHECK-LABEL: @variable_offsets(
; CHECK: entry:
; CHECK-NEXT: [[MEDIUM_OFFSET:%.*]] = sub i32 %n, 8
; CHECK-NEXT: [[MEDIUM:%.*]] = icmp ule i32 [[MEDIUM_OFFSET]], 8
; CHECK-NEXT: br i1 [[MEDIUM]], label %character.native, label %character.dispatch
; CHECK: character.dispatch:
; CHECK: [[SHORT:%.*]] = icmp ult i32 %n, 8
; CHECK: br i1 [[SHORT]], label %character.short, label %character.long
; CHECK: character.short:
; CHECK: icmp eq i32 %n, 0
; CHECK: load atomic i16
; CHECK: icmp ult i32 {{.*}}, %n
; CHECK: character.result{{[0-9]*}}:
; CHECK-NEXT: [[TINY:%.*]] = phi i32
; CHECK-NEXT: br label %character.done
; CHECK: character.long:
; CHECK: [[POS:%.*]] = icmp sgt i32 %n, 16
; CHECK: br i1 [[POS]], label %character.short-prefix, label %character.native
; CHECK-NOT: select
; CHECK: character.short-prefix:
; CHECK: load atomic i16
; CHECK: icmp ugt i16 {{.*}}, 255
; CHECK: store atomic i8
; CHECK: icmp ult i32 {{.*}}, 8
; CHECK: [[PREFIX:%.*]] = phi i32
; CHECK: [[FULL:%.*]] = icmp eq i32 [[PREFIX]], 8
; CHECK-NOT: and i1
; CHECK: br i1 [[FULL]], label %character.tail, label %character.done
; CHECK: character.native:
; CHECK-NOT: phi
; CHECK: [[NATIVE:%.*]] = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 true, i1 false){{$}}
; CHECK-NOT: add i32
; CHECK: br label %character.done
; CHECK: character.tail:
; CHECK: [[SP:%.*]] = add i32 %sp, 8
; CHECK: [[DP:%.*]] = add i32 %dp, 8
; CHECK: [[LEFT:%.*]] = sub i32 %n, 8
; CHECK: [[TAIL:%.*]] = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 [[SP]], ptr addrspace(1) %dst, i32 [[DP]], i32 [[LEFT]], i1 true, i1 false){{$}}
; CHECK: [[TOTAL:%.*]] = add i32 [[TAIL]], 8
; CHECK: phi i32 [ [[NATIVE]], %character.native ], [ [[TINY]], %character.result{{[0-9]*}} ], [ [[PREFIX]], %character.result{{[0-9]*}} ], [ [[TOTAL]], %character.tail ]
; CHECK: ret i32
; REPEAT-LABEL: @variable_offsets(
; REPEAT: character.short:
; REPEAT: character.short-prefix:
; REPEAT-NOT: character.short-prefix{{[0-9]*}}:
; REPEAT: call hotspotcc i32 @jeandle.encode_array({{.*}}){{$}}
; REPEAT: call hotspotcc i32 @jeandle.encode_array({{.*}}){{$}}
; REPEAT: ret i32
; EARLY-LABEL: @variable_offsets(
; EARLY-NOT: load atomic
; EARLY: call hotspotcc i32 @jeandle.encode_array({{.*}}), !jeandle.character.short-prefix
; EARLY: ret i32
define i32 @variable_offsets(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp, i32 %dp, i32 %n) {
entry:
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 true, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}

; A dynamic destination alone can justify the hint. ASCII checks retain
; their narrower bound, and source and destination may be the same array.
; CHECK-LABEL: @destination_only(
; CHECK: [[DEST_MEDIUM_OFFSET:%.*]] = sub i32 %n, 8
; CHECK: icmp ule i32 [[DEST_MEDIUM_OFFSET]], 8
; CHECK: icmp ult i32 %n, 8
; CHECK: load atomic i16
; CHECK: icmp ult i32 {{.*}}, %n
; CHECK: icmp sgt i32 %n, 16
; CHECK: load atomic i16
; CHECK: icmp ugt i16 {{.*}}, 127
; CHECK: store atomic i8
; CHECK: add i32 %dp, 8
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}){{$}}
; CHECK: ret i32
define i32 @destination_only(ptr addrspace(1) %array, i32 %dp, i32 %n) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %array, i32 0, ptr addrspace(1) %array, i32 %dp, i32 %n, i1 true, i1 true), !jeandle.character.short-prefix !0
  ret i32 %r
}

; A short positive count cannot read beyond its own range. Count four exposes
; only four characters even though the profitability hint allows eight.
; CHECK-LABEL: @four(
; CHECK: load atomic i16
; CHECK-NOT: call
; CHECK: ret i32
define i32 @four(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 4, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}

; Known count eight keeps direct scalar expansion at the medium boundary.
; CHECK-LABEL: @eight(
; CHECK-NOT: sub
; CHECK-COUNT-8: load atomic i16
; CHECK-NOT: call
; CHECK: ret i32
define i32 @eight(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 8, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}

; Known counts through the scalar limit retain the ordinary profitability
; policy. An external source and destination do not justify expansion here.
; CHECK-LABEL: @nine(
; CHECK-NOT: load atomic
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}i32 9,{{.*}}), !jeandle.character.short-prefix
; CHECK: ret i32
define i32 @nine(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 9, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}
; CHECK-LABEL: @sixteen(
; CHECK-NOT: load atomic
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}i32 16,{{.*}}), !jeandle.character.short-prefix
; CHECK: ret i32
define i32 @sixteen(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 16, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}

; The next count may expose eight successful characters before its tail.
; CHECK-LABEL: @seventeen(
; CHECK-NOT: character.short:
; CHECK-NOT: select
; CHECK: load atomic i16
; CHECK: icmp ult i32 {{.*}}, 8
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}){{$}}
; CHECK: ret i32
define i32 @seventeen(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 17, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}

; A known long count still gets only the bounded prefix and a native tail.
; CHECK-LABEL: @sixtyfour(
; CHECK-NOT: character.short:
; CHECK: load atomic i16
; CHECK: icmp ult i32 {{.*}}, 8
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}){{$}}
; CHECK: ret i32
define i32 @sixtyfour(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 64, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}

; Negative constants retain the original operation. Zero needs no accesses.
; CHECK-LABEL: @negative(
; CHECK-NOT: load atomic
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}i32 -1,
; CHECK: ret i32
define i32 @negative(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 -1, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}
; CHECK-LABEL: @zero(
; CHECK-NOT: load atomic
; CHECK-NOT: call
; CHECK: [[EMPTY:%.*]] = phi i32 [ 0,
; CHECK: ret i32 [[EMPTY]]
define i32 @zero(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 0, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
}

; Unhinted variable offsets retain the existing native policy.
; CHECK-LABEL: @unhinted(
; CHECK-NOT: load atomic
; CHECK-NOT: icmp
; CHECK: call hotspotcc i32 @jeandle.encode_array
; CHECK: ret i32
define i32 @unhinted(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp, i32 %dp, i32 %n) {
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 true, i1 false)
  ret i32 %r
}

; Contextual constants use the ordinary short/native split after LVI. A
; shared callee profile must not override the caller's constant offsets.
; CHECK-LABEL: @contextual_offsets(
; CHECK-NOT: character.short-prefix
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
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 true, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
exit:
  ret i32 -1
}

; A count exposed by caller control flow uses only the fixed prefix loop.
; CHECK-LABEL: @contextual_seventeen(
; CHECK-NOT: character.short:
; CHECK: load atomic i16
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}i32 17,{{.*}}){{$}}
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}i32 9,{{.*}}){{$}}
; CHECK: ret i32
define i32 @contextual_seventeen(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp, i32 %n) {
entry:
  %known = icmp eq i32 %n, 17
  br i1 %known, label %encode, label %exit
encode:
  %r = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 0, i32 %n, i1 false, i1 false), !jeandle.character.short-prefix !0
  ret i32 %r
exit:
  ret i32 -1
}

; A later plan can consume the first prefix/native result as its count.
; CHECK-LABEL: @dependent_calls(
; CHECK: sub i32 %n, 8
; CHECK: icmp ule i32 {{.*}}, 8
; CHECK: icmp ult i32 %n, 8
; CHECK: icmp sgt i32 %n, 16
; CHECK: [[FIRST:%.*]] = phi i32 [ {{.*}}, %character.native ], [ {{.*}}, %character.result{{[0-9]*}} ], [ {{.*}}, %character.result{{[0-9]*}} ], [ {{.*}}, %character.tail ]
; CHECK: sub i32 [[FIRST]], 8
; CHECK: icmp ule i32 {{.*}}, 8
; CHECK: icmp ult i32 [[FIRST]], 8
; CHECK: icmp sgt i32 [[FIRST]], 16
; CHECK: call hotspotcc i32 @jeandle.encode_array({{.*}}){{$}}
; CHECK: ret i32
define i32 @dependent_calls(ptr addrspace(1) %src, ptr addrspace(1) %dst, i32 %sp, i32 %dp, i32 %n) {
  %a = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %n, i1 false, i1 true), !jeandle.character.short-prefix !0
  %b = call hotspotcc i32 @jeandle.encode_array(ptr addrspace(1) %src, i32 %sp, ptr addrspace(1) %dst, i32 %dp, i32 %a, i1 false, i1 true), !jeandle.character.short-prefix !0
  ret i32 %b
}

!0 = !{}
