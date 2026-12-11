; RUN: opt -S -passes=java-op-length-folding -verify-each %s | FileCheck %s
;
; Merge graphs that projectAllocationProperty rejects, and the two depths
; on either side of its limit. A rejected graph leaves the IR untouched:
; the query call stays and no property PHI is built. -verify-each runs the
; verifier on the output of the pass, so each function also asserts that
; the IR verifies. Depth is counted from the receiver: it is at depth 0 and
; every incoming value one deeper. MaxAllocationPropertyDepth is 32.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) readonly)

declare i32 @__gxx_personality_v0(...)
declare void @may_throw()
declare ptr addrspace(1) @opaque()

; A receiver that is the PHI of a landing pad block. A PHI in an EH pad
; is not walked. The merge joins the two exception edges, and each
; incoming value is an allocation.
; CHECK-LABEL: define i32 @receiver_in_eh_pad(
; CHECK-NOT: phi i32
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK: ret i32
define i32 @receiver_in_eh_pad() gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a5 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  invoke void @may_throw() to label %next unwind label %lpad
next:
  %a7 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 7, i32 72, i32 16, i32 1048576, i1 false, i1 false)
  invoke void @may_throw() to label %exit unwind label %lpad
lpad:
  %p = phi ptr addrspace(1) [ %a5, %entry ], [ %a7, %next ]
  %lp = landingpad i64 cleanup
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
exit:
  ret i32 0
}

; A merge graph of 31 levels: a bottom merge of two allocations of
; different lengths and a chain of single-predecessor PHIs above it.
; The allocations are reached at depth 31 and the query folds: every
; merge of the chain denotes both lengths, so each one gets a property PHI.
; CHECK-LABEL: define i32 @merge_depth_31(
; CHECK-NOT: @jeandle.arraylength
; CHECK: %[[BOTTOM:.*]] = phi i32 [ 5, %left ], [ 7, %right ]
; CHECK-COUNT-29: phi i32
; CHECK: %[[LEN:.*]] = phi i32 [ %{{.*}}, %m29 ]
; CHECK-NOT: phi i32
; CHECK-NOT: @jeandle.arraylength
; CHECK: ret i32 %[[LEN]]
define i32 @merge_depth_31(i1 %c) gc "hotspotgc" {
entry:
  %a5 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %a7 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 7, i32 72, i32 16, i32 1048576, i1 false, i1 false)
  br i1 %c, label %left, label %right
left:
  br label %m0
right:
  br label %m0
m0:
  %p0 = phi ptr addrspace(1) [ %a5, %left ], [ %a7, %right ]
  br label %m1
m1:
  %p1 = phi ptr addrspace(1) [ %p0, %m0 ]
  br label %m2
m2:
  %p2 = phi ptr addrspace(1) [ %p1, %m1 ]
  br label %m3
m3:
  %p3 = phi ptr addrspace(1) [ %p2, %m2 ]
  br label %m4
m4:
  %p4 = phi ptr addrspace(1) [ %p3, %m3 ]
  br label %m5
m5:
  %p5 = phi ptr addrspace(1) [ %p4, %m4 ]
  br label %m6
m6:
  %p6 = phi ptr addrspace(1) [ %p5, %m5 ]
  br label %m7
m7:
  %p7 = phi ptr addrspace(1) [ %p6, %m6 ]
  br label %m8
m8:
  %p8 = phi ptr addrspace(1) [ %p7, %m7 ]
  br label %m9
m9:
  %p9 = phi ptr addrspace(1) [ %p8, %m8 ]
  br label %m10
m10:
  %p10 = phi ptr addrspace(1) [ %p9, %m9 ]
  br label %m11
m11:
  %p11 = phi ptr addrspace(1) [ %p10, %m10 ]
  br label %m12
m12:
  %p12 = phi ptr addrspace(1) [ %p11, %m11 ]
  br label %m13
m13:
  %p13 = phi ptr addrspace(1) [ %p12, %m12 ]
  br label %m14
m14:
  %p14 = phi ptr addrspace(1) [ %p13, %m13 ]
  br label %m15
m15:
  %p15 = phi ptr addrspace(1) [ %p14, %m14 ]
  br label %m16
m16:
  %p16 = phi ptr addrspace(1) [ %p15, %m15 ]
  br label %m17
m17:
  %p17 = phi ptr addrspace(1) [ %p16, %m16 ]
  br label %m18
m18:
  %p18 = phi ptr addrspace(1) [ %p17, %m17 ]
  br label %m19
m19:
  %p19 = phi ptr addrspace(1) [ %p18, %m18 ]
  br label %m20
m20:
  %p20 = phi ptr addrspace(1) [ %p19, %m19 ]
  br label %m21
m21:
  %p21 = phi ptr addrspace(1) [ %p20, %m20 ]
  br label %m22
m22:
  %p22 = phi ptr addrspace(1) [ %p21, %m21 ]
  br label %m23
m23:
  %p23 = phi ptr addrspace(1) [ %p22, %m22 ]
  br label %m24
m24:
  %p24 = phi ptr addrspace(1) [ %p23, %m23 ]
  br label %m25
m25:
  %p25 = phi ptr addrspace(1) [ %p24, %m24 ]
  br label %m26
m26:
  %p26 = phi ptr addrspace(1) [ %p25, %m25 ]
  br label %m27
m27:
  %p27 = phi ptr addrspace(1) [ %p26, %m26 ]
  br label %m28
m28:
  %p28 = phi ptr addrspace(1) [ %p27, %m27 ]
  br label %m29
m29:
  %p29 = phi ptr addrspace(1) [ %p28, %m28 ]
  br label %m30
m30:
  %p30 = phi ptr addrspace(1) [ %p29, %m29 ]
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p30)
  ret i32 %len
}

; The same graph with 32 levels. The allocations are reached at depth
; 32, the limit itself, and the query still folds.
; CHECK-LABEL: define i32 @merge_depth_32(
; CHECK-NOT: @jeandle.arraylength
; CHECK: %[[BOTTOM:.*]] = phi i32 [ 5, %left ], [ 7, %right ]
; CHECK-COUNT-30: phi i32
; CHECK: %[[LEN:.*]] = phi i32 [ %{{.*}}, %m30 ]
; CHECK-NOT: phi i32
; CHECK-NOT: @jeandle.arraylength
; CHECK: ret i32 %[[LEN]]
define i32 @merge_depth_32(i1 %c) gc "hotspotgc" {
entry:
  %a5 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %a7 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 7, i32 72, i32 16, i32 1048576, i1 false, i1 false)
  br i1 %c, label %left, label %right
left:
  br label %m0
right:
  br label %m0
m0:
  %p0 = phi ptr addrspace(1) [ %a5, %left ], [ %a7, %right ]
  br label %m1
m1:
  %p1 = phi ptr addrspace(1) [ %p0, %m0 ]
  br label %m2
m2:
  %p2 = phi ptr addrspace(1) [ %p1, %m1 ]
  br label %m3
m3:
  %p3 = phi ptr addrspace(1) [ %p2, %m2 ]
  br label %m4
m4:
  %p4 = phi ptr addrspace(1) [ %p3, %m3 ]
  br label %m5
m5:
  %p5 = phi ptr addrspace(1) [ %p4, %m4 ]
  br label %m6
m6:
  %p6 = phi ptr addrspace(1) [ %p5, %m5 ]
  br label %m7
m7:
  %p7 = phi ptr addrspace(1) [ %p6, %m6 ]
  br label %m8
m8:
  %p8 = phi ptr addrspace(1) [ %p7, %m7 ]
  br label %m9
m9:
  %p9 = phi ptr addrspace(1) [ %p8, %m8 ]
  br label %m10
m10:
  %p10 = phi ptr addrspace(1) [ %p9, %m9 ]
  br label %m11
m11:
  %p11 = phi ptr addrspace(1) [ %p10, %m10 ]
  br label %m12
m12:
  %p12 = phi ptr addrspace(1) [ %p11, %m11 ]
  br label %m13
m13:
  %p13 = phi ptr addrspace(1) [ %p12, %m12 ]
  br label %m14
m14:
  %p14 = phi ptr addrspace(1) [ %p13, %m13 ]
  br label %m15
m15:
  %p15 = phi ptr addrspace(1) [ %p14, %m14 ]
  br label %m16
m16:
  %p16 = phi ptr addrspace(1) [ %p15, %m15 ]
  br label %m17
m17:
  %p17 = phi ptr addrspace(1) [ %p16, %m16 ]
  br label %m18
m18:
  %p18 = phi ptr addrspace(1) [ %p17, %m17 ]
  br label %m19
m19:
  %p19 = phi ptr addrspace(1) [ %p18, %m18 ]
  br label %m20
m20:
  %p20 = phi ptr addrspace(1) [ %p19, %m19 ]
  br label %m21
m21:
  %p21 = phi ptr addrspace(1) [ %p20, %m20 ]
  br label %m22
m22:
  %p22 = phi ptr addrspace(1) [ %p21, %m21 ]
  br label %m23
m23:
  %p23 = phi ptr addrspace(1) [ %p22, %m22 ]
  br label %m24
m24:
  %p24 = phi ptr addrspace(1) [ %p23, %m23 ]
  br label %m25
m25:
  %p25 = phi ptr addrspace(1) [ %p24, %m24 ]
  br label %m26
m26:
  %p26 = phi ptr addrspace(1) [ %p25, %m25 ]
  br label %m27
m27:
  %p27 = phi ptr addrspace(1) [ %p26, %m26 ]
  br label %m28
m28:
  %p28 = phi ptr addrspace(1) [ %p27, %m27 ]
  br label %m29
m29:
  %p29 = phi ptr addrspace(1) [ %p28, %m28 ]
  br label %m30
m30:
  %p30 = phi ptr addrspace(1) [ %p29, %m29 ]
  br label %m31
m31:
  %p31 = phi ptr addrspace(1) [ %p30, %m30 ]
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p31)
  ret i32 %len
}

; The same graph with 33 levels. The allocations would be reached at
; depth 33, one past the limit: the walk gives up and the query is kept.
; CHECK-LABEL: define i32 @merge_depth_33(
; CHECK-NOT: phi i32
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK: ret i32
define i32 @merge_depth_33(i1 %c) gc "hotspotgc" {
entry:
  %a5 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %a7 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 7, i32 72, i32 16, i32 1048576, i1 false, i1 false)
  br i1 %c, label %left, label %right
left:
  br label %m0
right:
  br label %m0
m0:
  %p0 = phi ptr addrspace(1) [ %a5, %left ], [ %a7, %right ]
  br label %m1
m1:
  %p1 = phi ptr addrspace(1) [ %p0, %m0 ]
  br label %m2
m2:
  %p2 = phi ptr addrspace(1) [ %p1, %m1 ]
  br label %m3
m3:
  %p3 = phi ptr addrspace(1) [ %p2, %m2 ]
  br label %m4
m4:
  %p4 = phi ptr addrspace(1) [ %p3, %m3 ]
  br label %m5
m5:
  %p5 = phi ptr addrspace(1) [ %p4, %m4 ]
  br label %m6
m6:
  %p6 = phi ptr addrspace(1) [ %p5, %m5 ]
  br label %m7
m7:
  %p7 = phi ptr addrspace(1) [ %p6, %m6 ]
  br label %m8
m8:
  %p8 = phi ptr addrspace(1) [ %p7, %m7 ]
  br label %m9
m9:
  %p9 = phi ptr addrspace(1) [ %p8, %m8 ]
  br label %m10
m10:
  %p10 = phi ptr addrspace(1) [ %p9, %m9 ]
  br label %m11
m11:
  %p11 = phi ptr addrspace(1) [ %p10, %m10 ]
  br label %m12
m12:
  %p12 = phi ptr addrspace(1) [ %p11, %m11 ]
  br label %m13
m13:
  %p13 = phi ptr addrspace(1) [ %p12, %m12 ]
  br label %m14
m14:
  %p14 = phi ptr addrspace(1) [ %p13, %m13 ]
  br label %m15
m15:
  %p15 = phi ptr addrspace(1) [ %p14, %m14 ]
  br label %m16
m16:
  %p16 = phi ptr addrspace(1) [ %p15, %m15 ]
  br label %m17
m17:
  %p17 = phi ptr addrspace(1) [ %p16, %m16 ]
  br label %m18
m18:
  %p18 = phi ptr addrspace(1) [ %p17, %m17 ]
  br label %m19
m19:
  %p19 = phi ptr addrspace(1) [ %p18, %m18 ]
  br label %m20
m20:
  %p20 = phi ptr addrspace(1) [ %p19, %m19 ]
  br label %m21
m21:
  %p21 = phi ptr addrspace(1) [ %p20, %m20 ]
  br label %m22
m22:
  %p22 = phi ptr addrspace(1) [ %p21, %m21 ]
  br label %m23
m23:
  %p23 = phi ptr addrspace(1) [ %p22, %m22 ]
  br label %m24
m24:
  %p24 = phi ptr addrspace(1) [ %p23, %m23 ]
  br label %m25
m25:
  %p25 = phi ptr addrspace(1) [ %p24, %m24 ]
  br label %m26
m26:
  %p26 = phi ptr addrspace(1) [ %p25, %m25 ]
  br label %m27
m27:
  %p27 = phi ptr addrspace(1) [ %p26, %m26 ]
  br label %m28
m28:
  %p28 = phi ptr addrspace(1) [ %p27, %m27 ]
  br label %m29
m29:
  %p29 = phi ptr addrspace(1) [ %p28, %m28 ]
  br label %m30
m30:
  %p30 = phi ptr addrspace(1) [ %p29, %m29 ]
  br label %m31
m31:
  %p31 = phi ptr addrspace(1) [ %p30, %m30 ]
  br label %m32
m32:
  %p32 = phi ptr addrspace(1) [ %p31, %m31 ]
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p32)
  ret i32 %len
}

; A cycle of two PHIs that refer to each other and to a function argument.
; No allocation takes part in the cycle, and the argument is an opaque
; leaf: the walk fails on it.
; CHECK-LABEL: define i32 @cycle_with_argument(
; CHECK-NOT: phi i32
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK: ret i32
define i32 @cycle_with_argument(ptr addrspace(1) %arg, i1 %more) gc "hotspotgc" {
entry:
  br label %header
header:
  %p = phi ptr addrspace(1) [ %arg, %entry ], [ %q, %latch ]
  br i1 %more, label %body, label %exit
body:
  br label %latch
latch:
  %q = phi ptr addrspace(1) [ %p, %body ]
  br label %header
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
}

; A cycle in which no value at all is an allocation: every merge denotes
; one of the others, so no property reaches the cycle and the projection
; gives it up. Reachable code cannot hold such a cycle, because a value
; that enters a cycle from outside is an allocation or is rejected as an
; opaque leaf; this one sits in unreachable code.
; CHECK-LABEL: define i32 @cycle_without_allocation(
; CHECK-NOT: phi i32
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK: ret i32
define i32 @cycle_without_allocation(i1 %more) gc "hotspotgc" {
entry:
  ret i32 0
dead.a:
  %p = phi ptr addrspace(1) [ %q, %dead.b ]
  br i1 %more, label %dead.c, label %dead.b
dead.b:
  %q = phi ptr addrspace(1) [ %p, %dead.a ]
  br label %dead.a
dead.c:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
}

; An empty PHI as the receiver: a PHI without incoming values is not
; walked. Only a block without predecessors can hold one.
; CHECK-LABEL: define i32 @empty_phi_receiver(
; CHECK-NOT: phi i32
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK: ret i32
define i32 @empty_phi_receiver() gc "hotspotgc" {
entry:
  ret i32 0
dead:
  %p = phi ptr addrspace(1)
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
}

; A merge graph that meets the result of a call that is not an
; allocation. The call result is a leaf without a property: the walk
; fails on it.
; CHECK-LABEL: define i32 @non_allocation_call(
; CHECK-NOT: phi i32
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK: ret i32
define i32 @non_allocation_call(i1 %c) gc "hotspotgc" {
entry:
  %a5 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 56, i32 16, i32 1048576, i1 false, i1 false)
  %x = call ptr addrspace(1) @opaque()
  br i1 %c, label %left, label %right
left:
  br label %merge
right:
  br label %merge
merge:
  %p = phi ptr addrspace(1) [ %a5, %left ], [ %x, %right ]
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
}

!java-method-compilation = !{}
