; REQUIRES: native
; RUN: lli %s
; RUN: opt -passes=jeandle-null-check-elimination -verify-each -S %s -o %t
; RUN: lli %t

; A keep edge must carry the most recent reset, even if both incoming
; references are known non-null on their respective backedges.
@a = addrspace(1) global i8 10
@b = addrspace(1) global i8 20

define ptr addrspace(1) @choose(ptr addrspace(1) %first, ptr addrspace(1) nonnull %next) {
entry:
  br label %check
check:
  %idx = phi i32 [ 0, %entry ], [ 1, %reset ], [ 2, %keep ]
  %v = phi ptr addrspace(1) [ %first, %entry ], [ %v, %keep ], [ %next, %reset ]
  %ok = icmp ne ptr addrspace(1) %v, null
  br i1 %ok, label %body, label %fail
body:
  %live = phi ptr addrspace(1) [ %v, %check ]
  %i = phi i32 [ %idx, %check ]
  switch i32 %i, label %exit [ i32 0, label %reset
                                i32 1, label %keep ]
reset:
  br label %check
keep:
  br label %check
exit:
  ret ptr addrspace(1) %live
fail:
  ret ptr addrspace(1) null
}

; Reverse the order of the incoming edges and keep a second loop-carried
; value. A null reset must reach the failure edge with the current count.
define i32 @repeat(ptr addrspace(1) %next) {
entry:
  br label %check
check:
  %v = phi ptr addrspace(1) [ @a, %entry ], [ %next, %reset ], [ %v, %keep ]
  %n = phi i32 [ 0, %entry ], [ %n1, %reset ], [ %n1, %keep ]
  %sum = phi i32 [ 0, %entry ], [ %s1, %reset ], [ %s1, %keep ]
  %ok = icmp ne ptr addrspace(1) %v, null
  br i1 %ok, label %body, label %fail
body:
  %live = phi ptr addrspace(1) [ %v, %check ]
  %i = phi i32 [ %n, %check ]
  %s = phi i32 [ %sum, %check ]
  %x = load i8, ptr addrspace(1) %live
  %y = zext i8 %x to i32
  %s1 = add i32 %s, %y
  %n1 = add i32 %i, 1
  %bit = and i32 %i, 1
  %even = icmp eq i32 %bit, 0
  %more = icmp ult i32 %n1, 7
  br i1 %more, label %select, label %exit
select:
  br i1 %even, label %reset, label %keep
reset:
  br label %check
keep:
  br label %check
exit:
  ret i32 %s1
fail:
  %prior = phi i32 [ %sum, %check ]
  ret i32 %prior
}

define i32 @main() {
  %p = call ptr addrspace(1) @choose(ptr addrspace(1) @a, ptr addrspace(1) @b)
  %q = call ptr addrspace(1) @choose(ptr addrspace(1) null, ptr addrspace(1) @b)
  %ok = icmp eq ptr addrspace(1) %p, @b
  %empty = icmp eq ptr addrspace(1) %q, null
  %both = and i1 %ok, %empty
  %r = call i32 @repeat(ptr addrspace(1) @b)
  %t = call i32 @repeat(ptr addrspace(1) null)
  %alternating = icmp eq i32 %r, 130
  %stopped = icmp eq i32 %t, 10
  %repeat.ok = and i1 %alternating, %stopped
  %all = and i1 %both, %repeat.ok
  %rc = select i1 %all, i32 0, i32 1
  ret i32 %rc
}

!java-method-compilation = !{}
