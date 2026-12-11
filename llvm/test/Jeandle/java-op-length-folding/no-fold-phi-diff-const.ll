; RUN: opt -S -passes=java-op-length-folding -verify-each %s | FileCheck %s

; Different array lengths become scalar PHIs. A mutual cycle carrying a
; different length resolves to two property PHIs: a = phi(alloc10, b);
; b = phi(a, alloc20) — at runtime a CAN be the 20-array, so the cycle must
; contribute the back-edge property rather than "no information".
;
; Conservative fallback: a phi with an undef incoming.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) readonly)

declare i32 @__gxx_personality_v0(...)
declare void @state()

define i32 @test_phi_diff_const(i1 %c) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  br i1 %c, label %t, label %f
t:
  %a0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
           ptr inttoptr (i64 12345 to ptr), i32 10, i32 56, i32 16, i32 1048576, i1 false, i1 false)
        to label %m unwind label %u
f:
  %a1 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
           ptr inttoptr (i64 12345 to ptr), i32 20, i32 96, i32 16, i32 1048576, i1 false, i1 false)
        to label %m unwind label %u
m:
  %p = phi ptr addrspace(1) [ %a0, %t ], [ %a1, %f ]
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

define i32 @test_phi_edge_lengths(i1 %c, i32 %n) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  br i1 %c, label %left, label %right
left:
  %first = add i32 %n, 1
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
      ptr inttoptr (i64 12345 to ptr), i32 %first, i32 0, i32 16, i32 1048576, i1 false, i1 false)
      to label %merge unwind label %unwind
right:
  %second = sub i32 %n, 1
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
      ptr inttoptr (i64 12345 to ptr), i32 %second, i32 0, i32 16, i32 1048576, i1 false, i1 false)
      to label %merge unwind label %unwind
merge:
  %obj = phi ptr addrspace(1) [ %a, %left ], [ %b, %right ]
  call void @state() [ "deopt"(i32 13, i32 13, i64 12, ptr addrspace(1) %obj) ]
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %obj)
  ret i32 %len
unwind:
  %ex = landingpad i64 cleanup
  resume i64 %ex
}

define i32 @test_mutual_cycle_distinct_lengths(i1 %c0, i1 %c1) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %x = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
          ptr inttoptr (i64 12345 to ptr), i32 10, i32 56, i32 16, i32 1048576, i1 false, i1 false)
       to label %d unwind label %u
d:
  br i1 %c0, label %h, label %g
g:
  %y = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
          ptr inttoptr (i64 12345 to ptr), i32 20, i32 96, i32 16, i32 1048576, i1 false, i1 false)
       to label %l unwind label %u
h:
  %a = phi ptr addrspace(1) [ %x, %d ], [ %b, %l ]
  br i1 %c1, label %l, label %exit
l:
  %b = phi ptr addrspace(1) [ %a, %h ], [ %y, %g ]
  br label %h
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %a)
  ret i32 %len
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

define i32 @test_phi_undef(i1 %c) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  br i1 %c, label %t, label %m
t:
  %a0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(
           ptr inttoptr (i64 12345 to ptr), i32 10, i32 56, i32 16, i32 1048576, i1 false, i1 false)
        to label %m unwind label %u
m:
  %p = phi ptr addrspace(1) [ %a0, %t ], [ undef, %entry ]
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; CHECK-LABEL: define i32 @test_phi_diff_const
; CHECK: %[[LEN:.*]] = phi i32 [ 10, %t ], [ 20, %f ]
; CHECK: ret i32 %[[LEN]]

; CHECK-LABEL: define i32 @test_phi_edge_lengths
; CHECK: %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_array
; CHECK: to label %merge unwind label %unwind
; CHECK: %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_array
; CHECK: to label %merge unwind label %unwind
; CHECK: %obj = phi ptr addrspace(1) [ %a, %left ], [ %b, %right ]
; CHECK: [[EDGE_LEN:%.*]] = phi i32 [ %first, %left ], [ %second, %right ]
; CHECK: call void @state() [ "deopt"(i32 13, i32 13, i64 12, ptr addrspace(1) %obj) ]
; CHECK-NEXT: ret i32 [[EDGE_LEN]]

; CHECK-LABEL: define i32 @test_mutual_cycle_distinct_lengths
; CHECK: %[[A:.*]] = phi i32 [ 10, %d ], [ %[[B:.*]], %l ]
; CHECK: %[[B]] = phi i32 [ %[[A]], %h ], [ 20, %g ]
; CHECK-NOT: jeandle.arraylength
; CHECK: ret i32 %[[A]]

; CHECK-LABEL: define i32 @test_phi_undef
; CHECK: %len = call hotspotcc i32 @jeandle.arraylength

!java-method-compilation = !{}
