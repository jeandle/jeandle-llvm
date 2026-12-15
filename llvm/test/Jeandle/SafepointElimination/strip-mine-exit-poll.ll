; RUN: opt -verify-each -jeandle-verify-safepoint-coverage=fatal -passes='loop-simplify,lcssa,safepoint-strip-mining,safepoint-budget-strip-mining,safepoint-poll-elimination<after-strip-mining>,verify<jeandle-safepoint-coverage>' -S %s | FileCheck %s

declare hotspotcc void @jeandle.safepoint_poll()
declare void @service()
declare void @leaf() "gc-leaf-function"
declare i32 @personality(...)

; Only a continuing batch needs the backedge state. The return poll sees
; the original result even on the zero-trip path.
define i32 @return_poll(i1 %skip, i32 %x) "java-method" {
; CHECK-LABEL: @return_poll(
; CHECK: br i1 %skip, label %return, label %enter
; CHECK: exit:
; CHECK-NEXT: %result = phi i32 [ %sum.outer.next, %loop.outer.latch ]
; CHECK: return:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 23, i32 %value) ]
; CHECK-NEXT: ret i32 %value
; CHECK: loop.outer.latch:
; CHECK: %iv.poll.state = phi i32 [ %iv, %loop ]
; CHECK: %outer.cond = icmp slt i32 %outer.iv.next, 2048
; CHECK-NEXT: br i1 %outer.cond, label %loop.outer.poll, label %exit
; CHECK: loop.outer.poll:
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() #[[EDGE:[0-9]+]] [ "deopt"(i32 19, i32 %iv.poll.state, i32 %outer.iv.next, i32 %sum.outer.next) ]
; CHECK-NEXT: br label %loop.outer
entry:
  br i1 %skip, label %return, label %enter
enter:
  br label %loop
loop:
  %iv = phi i32 [ 0, %enter ], [ %next, %loop ]
  %sum = phi i32 [ %x, %enter ], [ %add, %loop ]
  %add = add i32 %sum, %iv
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 19, i32 %iv, i32 %next, i32 %add) ]
  %done = icmp eq i32 %next, 2048
  br i1 %done, label %exit, label %loop
exit:
  %result = phi i32 [ %add, %loop ]
  br label %return
return:
  %value = phi i32 [ %result, %exit ], [ %x, %entry ]
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 23, i32 %value) ]
  ret i32 %value
}

; A service before the inner loop covers the parent's own backedge. It
; cannot replace the parent poll needed after the final batch.
define void @parent_poll(i32 noundef %n, ptr %out) "java-method" {
; CHECK-LABEL: @parent_poll(
; CHECK: parent:
; CHECK: call void @service() [ "deopt"(i32 %j) ]
; CHECK: latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #[[EXIT:[0-9]+]] [ "deopt"(i32 34, i32 %inc) ]
; CHECK: loop.outer.latch:
; CHECK: br i1 %outer.cond, label %loop.outer.poll, label %latch
; CHECK: loop.outer.poll:
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() #[[EDGE]] [ "deopt"(i32 28, i32 %outer.iv.next) ]
entry:
  br label %parent
parent:
  %j = phi i32 [ 0, %entry ], [ %inc, %latch ]
  call void @service() [ "deopt"(i32 %j) ]
  br label %loop
loop:
  %iv = phi i32 [ 0, %parent ], [ %next, %loop ]
  store volatile i32 %iv, ptr %out
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 28, i32 %next) ]
  %done = icmp eq i32 %next, 2048
  br i1 %done, label %latch, label %loop
latch:
  %inc = add i32 %j, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 34, i32 %inc) ]
  %more = icmp slt i32 %inc, %n
  br i1 %more, label %parent, label %exit
exit:
  ret void
}

; A post-tested source always has a first iteration. Its two exit arms
; provide independent coverage, one by call and the other by poll.
define void @all_paths(i32 noundef %n, i1 %which, ptr %out) "java-method" {
; CHECK-LABEL: @all_paths(
; CHECK: br i1 %which, label %call, label %poll
; CHECK: call void @service() [ "deopt"(i32 40) ]
; CHECK: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 42) ]
; CHECK: loop.outer.latch:
; CHECK: %outer.cond = icmp slt i32 %outer.iv.next, %n
; CHECK-NEXT: br i1 %outer.cond, label %loop.outer.poll, label %exit
; CHECK: loop.outer.poll:
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() #[[EDGE]]
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  store volatile i32 %iv, ptr %out
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  br i1 %which, label %call, label %poll
call:
  call void @service() [ "deopt"(i32 40) ]
  ret void
poll:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 42) ]
  ret void
}

; A sibling path with just a leaf call cannot provide coverage.
define void @bypass(i1 %which) "java-method" {
; CHECK-LABEL: @bypass(
; CHECK: call void @leaf() [ "deopt"(i32 40) ]
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #[[EDGE]]
; CHECK-NEXT: br label %loop.outer
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, 1001
  br i1 %more, label %loop, label %exit
exit:
  br i1 %which, label %call, label %poll
call:
  call void @leaf() [ "deopt"(i32 40) ]
  ret void
poll:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 42) ]
  ret void
}

; The normal destination polls, but an exceptional continuation bypasses it.
define void @unwind() "java-method" personality ptr @personality {
; CHECK-LABEL: @unwind(
; CHECK: invoke void @leaf()
; CHECK: resume
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #[[EDGE]]
; CHECK-NEXT: br label %loop.outer
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, 1001
  br i1 %more, label %loop, label %exit
exit:
  invoke void @leaf() [ "deopt"(i32 40) ] to label %poll unwind label %catch
poll:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 42) ]
  ret void
catch:
  %lp = landingpad {ptr, i32} cleanup
  resume {ptr, i32} %lp
}

; Do not extend a batch across a memory operation to a later return poll.
define void @exit_store(ptr %out) "java-method" {
; CHECK-LABEL: @exit_store(
; CHECK: exit:
; CHECK-NEXT: store volatile i32 1, ptr %out
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 42) ]
; CHECK: loop.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #[[EDGE]]
; CHECK-NEXT: br label %loop.outer
entry:
  br label %loop
loop:
  %iv = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add nuw nsw i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %more = icmp slt i32 %next, 1001
  br i1 %more, label %loop, label %exit
exit:
  store volatile i32 1, ptr %out
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 42) ]
  ret void
}

; A sibling's poll can move when it is itself strip-mined. Its first
; iteration must not serve as the previous loop's final poll.
define void @sibling() "java-method" {
; CHECK-LABEL: @sibling(
; CHECK: br i1 %outer.cond{{[0-9]*}}, label %second.outer.poll, label %exit
; CHECK: second.outer.poll:
; CHECK-NEXT: call hotspotcc void @jeandle.safepoint_poll() #[[EDGE]] [ "deopt"(i32 22,
; CHECK-NEXT: br label %second.outer
; CHECK: first.outer.latch:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #[[EDGE]] [ "deopt"(i32 11,
; CHECK-NEXT: br label %first.outer
entry:
  br label %first
first:
  %i = phi i32 [ 0, %entry ], [ %inext, %first ]
  %inext = add nuw nsw i32 %i, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 11, i32 %inext) ]
  %a = icmp slt i32 %inext, 1001
  br i1 %a, label %first, label %second
second:
  %j = phi i32 [ 0, %first ], [ %jnext, %second ]
  %jnext = add nuw nsw i32 %j, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 22, i32 %jnext) ]
  %b = icmp slt i32 %jnext, 1001
  br i1 %b, label %second, label %exit
exit:
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 42) ]
  ret void
}

; CHECK-DAG: attributes #[[EDGE]] = { "jeandle.strip-mined-poll" }
; CHECK-DAG: attributes #[[EXIT]] = { "jeandle.strip-mined-exit-poll" }
!java-method-compilation = !{}
