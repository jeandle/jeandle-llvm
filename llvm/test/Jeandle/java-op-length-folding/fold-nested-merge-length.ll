; RUN: opt -S -passes=java-op-length-folding -verify-each %s | FileCheck %s

; Projection follows the receiver's whole merge graph. Each property PHI or
; select sits where its receiver merge sits, so loop-carried merges and
; cycles between merges are covered.

declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) readonly)

declare i32 @__gxx_personality_v0(...)

; The body merge joins two allocations and feeds the loop header.
; CHECK-LABEL: define i32 @nested_loop_merge(
; CHECK: %[[LEN:.*]] = phi i32 [ 5, %preheader ], [ %[[INNER:.*]], %latch ]
; CHECK: %[[INNER]] = phi i32 [ 3, %then ], [ 7, %else ]
; CHECK-NOT: @jeandle.arraylength
; CHECK: ret i32 %[[LEN]]
define i32 @nested_loop_merge(i1 %flag, i1 %more) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 40, i32 16, i32 1048576, i1 false, i1 false)
        to label %preheader unwind label %u
preheader:
  br label %header
header:
  %p = phi ptr addrspace(1) [ %a0, %preheader ], [ %q, %latch ]
  br i1 %more, label %body, label %exit
body:
  br i1 %flag, label %then, label %else
then:
  %a1 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 3, i32 32, i32 16, i32 1048576, i1 false, i1 false)
        to label %merge unwind label %u
else:
  %a2 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 7, i32 48, i32 16, i32 1048576, i1 false, i1 false)
        to label %merge unwind label %u
merge:
  %q = phi ptr addrspace(1) [ %a1, %then ], [ %a2, %else ]
  br label %latch
latch:
  br label %header
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; A conditional reassignment reads the loop header value: a cycle of two PHIs.
; CHECK-LABEL: define i32 @conditional_reassignment(
; CHECK: %[[LEN:.*]] = phi i32 [ 5, %preheader ], [ %[[INNER:.*]], %latch ]
; CHECK: %[[INNER]] = phi i32 [ 7, %assign ], [ %[[LEN]], %skip ]
; CHECK-NOT: @jeandle.arraylength
; CHECK: ret i32 %[[LEN]]
define i32 @conditional_reassignment(i1 %flag, i1 %more) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 40, i32 16, i32 1048576, i1 false, i1 false)
        to label %preheader unwind label %u
preheader:
  br label %header
header:
  %p = phi ptr addrspace(1) [ %a0, %preheader ], [ %q, %latch ]
  br i1 %more, label %body, label %exit
body:
  br i1 %flag, label %assign, label %skip
assign:
  %a1 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 7, i32 48, i32 16, i32 1048576, i1 false, i1 false)
        to label %merge unwind label %u
skip:
  br label %merge
merge:
  %q = phi ptr addrspace(1) [ %a1, %assign ], [ %p, %skip ]
  br label %latch
latch:
  br label %header
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; Equal lengths around the cycle stay a single value. The length resolver
; settles this case before the projection is consulted.
; CHECK-LABEL: define i32 @uniform_cycle(
; CHECK-NOT: phi i32
; CHECK-NOT: @jeandle.arraylength
; CHECK: ret i32 5
define i32 @uniform_cycle(i1 %flag, i1 %more) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 40, i32 16, i32 1048576, i1 false, i1 false)
        to label %preheader unwind label %u
preheader:
  br label %header
header:
  %p = phi ptr addrspace(1) [ %a0, %preheader ], [ %q, %latch ]
  br i1 %more, label %body, label %exit
body:
  br i1 %flag, label %assign, label %skip
assign:
  %a1 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 40, i32 16, i32 1048576, i1 false, i1 false)
        to label %merge unwind label %u
skip:
  br label %merge
merge:
  %q = phi ptr addrspace(1) [ %a1, %assign ], [ %p, %skip ]
  br label %latch
latch:
  br label %header
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

; A select inside the loop joins two allocations of the body.
; CHECK-LABEL: define i32 @select_in_loop(
; CHECK: %[[LEN:.*]] = phi i32 [ 5, %preheader ], [ %[[SEL:.*]], %latch ]
; CHECK: %[[SEL]] = select i1 %flag, i32 3, i32 7
; CHECK-NOT: @jeandle.arraylength
; CHECK: ret i32 %[[LEN]]
define i32 @select_in_loop(i1 %flag, i1 %more) gc "hotspotgc" {
entry:
  %a0 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 40, i32 16, i32 1048576, i1 false, i1 false)
  br label %preheader
preheader:
  br label %header
header:
  %p = phi ptr addrspace(1) [ %a0, %preheader ], [ %s, %latch ]
  br i1 %more, label %body, label %exit
body:
  %a1 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 3, i32 32, i32 16, i32 1048576, i1 false, i1 false)
  %a2 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 7, i32 48, i32 16, i32 1048576, i1 false, i1 false)
  %s = select i1 %flag, ptr addrspace(1) %a1, ptr addrspace(1) %a2
  br label %latch
latch:
  br label %header
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
}

; A common length needs no new SSA value on the backedge. The selected
; array remains live independently of the query.
declare void @publish(ptr addrspace(1))
; CHECK-LABEL: define i32 @uniform_select_cycle(
; CHECK-NOT: allocation.property
; CHECK-NOT: @jeandle.arraylength
; CHECK: call void @publish(ptr addrspace(1) %next)
; CHECK-NEXT: ret i32 4
define i32 @uniform_select_cycle(i1 %flag, i1 %more) gc "hotspotgc" {
entry:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 4, i32 32, i32 16, i32 1048576, i1 false, i1 false)
  br label %loop
loop:
  %p = phi ptr addrspace(1) [ %a, %entry ], [ %next, %loop ]
  %next = select i1 %flag, ptr addrspace(1) %b, ptr addrspace(1) %p
  br i1 %more, label %loop, label %exit
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %next)
  call void @publish(ptr addrspace(1) %next)
  ret i32 %len
}

; Different lengths would require a new select on the cycle.
; CHECK-LABEL: define i32 @select_on_cycle(
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK: ret i32
define i32 @select_on_cycle(i1 %flag, i1 %more) gc "hotspotgc" {
entry:
  %a0 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 40, i32 16, i32 1048576, i1 false, i1 false)
  br label %header
header:
  %p = phi ptr addrspace(1) [ %a0, %entry ], [ %s, %merge ]
  br i1 %more, label %exit, label %body
body:
  %a1 = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 3, i32 32, i32 16, i32 1048576, i1 false, i1 false)
  br label %merge
merge:
  %s = select i1 %flag, ptr addrspace(1) %a1, ptr addrspace(1) %p
  br label %header
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
}

; An opaque leaf anywhere in the merge graph keeps the query.
; CHECK-LABEL: define i32 @nested_with_argument(
; CHECK: call hotspotcc i32 @jeandle.arraylength
; CHECK: ret i32
define i32 @nested_with_argument(ptr addrspace(1) %arg, i1 %flag, i1 %more) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %a0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 5, i32 40, i32 16, i32 1048576, i1 false, i1 false)
        to label %preheader unwind label %u
preheader:
  br label %header
header:
  %p = phi ptr addrspace(1) [ %a0, %preheader ], [ %q, %latch ]
  br i1 %more, label %body, label %exit
body:
  br i1 %flag, label %then, label %else
then:
  %a1 = invoke hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 12345 to ptr), i32 3, i32 32, i32 16, i32 1048576, i1 false, i1 false)
        to label %merge unwind label %u
else:
  br label %merge
merge:
  %q = phi ptr addrspace(1) [ %a1, %then ], [ %arg, %else ]
  br label %latch
latch:
  br label %header
exit:
  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %p)
  ret i32 %len
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

!java-method-compilation = !{}
