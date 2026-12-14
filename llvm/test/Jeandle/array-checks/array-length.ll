; RUN: opt -passes='jeandle-array-length-optimization' -jeandle-vm-callback-log=%S/Inputs/length-type.cblog -verify-each -S %s | FileCheck %s

declare i32 @jeandle.arraylength(ptr addrspace(1)) nounwind
declare void @opaque(ptr addrspace(1))

; A defined nonnull Java array has an immutable, safe-to-read length even
; when a preceding Java call does not return or the access is conditional.
define i32 @conditional_safe_header(ptr addrspace(1) noundef nonnull "java-klass"="101" %a, i32 %n, i1 %use) {
; CHECK-LABEL: define i32 @conditional_safe_header(
; CHECK: entry:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
; CHECK-NEXT: br label %loop
; CHECK: read:
; CHECK-NEXT: call void @opaque
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32
entry:
  br label %loop
loop:
  %i = phi i32 [0, %entry], [%next, %latch]
  br i1 %use, label %read, label %latch
read:
  call void @opaque(ptr addrspace(1) %a)
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  br label %latch
latch:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %next
}

; Array elements and unknown Java calls cannot change an array's length.
define i32 @cross_call(ptr addrspace(1) noundef %a) {
; CHECK-LABEL: define i32 @cross_call(
; CHECK: %first = call i32 @jeandle.arraylength
; CHECK: store atomic i32 12
; CHECK: call void @opaque
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: %sum = add i32 %first, %first
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %element = getelementptr i8, ptr addrspace(1) %a, i64 16
  store atomic i32 12, ptr addrspace(1) %element unordered, align 4
  call void @opaque(ptr addrspace(1) noundef %a)
  %second = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %sum = add i32 %first, %second
  ret i32 %sum
}

define i32 @safe_hoist(ptr addrspace(1) noundef %a, i32 %n) {
; CHECK-LABEL: define i32 @safe_hoist(
; CHECK: preheader:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
; CHECK-NEXT: br label %loop
; CHECK: loop:
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32
entry:
  %nonnull = icmp ne ptr addrspace(1) %a, null
  br i1 %nonnull, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [ 0, %preheader ], [ %next, %loop ]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  call void @opaque(ptr addrspace(1) noundef %a)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret i32 0
}

; An unexecuted null array must never be read in the preheader.
define void @conditional_null(ptr addrspace(1) noundef %a, i32 %n, i1 %access) {
; CHECK-LABEL: define void @conditional_null(
; CHECK: entry:
; CHECK-NEXT: br label %loop
; CHECK: read:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %latch ]
  br i1 %access, label %read, label %latch
read:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  br label %latch
latch:
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret void
}

define i32 @different_receivers(ptr addrspace(1) noundef %a, ptr addrspace(1) %b) {
; CHECK-LABEL: define i32 @different_receivers(
; CHECK: %first = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
; CHECK: %second = call i32 @jeandle.arraylength(ptr addrspace(1) %b)
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %second = call i32 @jeandle.arraylength(ptr addrspace(1) %b)
  %sum = add i32 %first, %second
  ret i32 %sum
}

define i32 @merged_receiver(ptr addrspace(1) noundef %a, ptr addrspace(1) %b, i1 %c) {
; CHECK-LABEL: define i32 @merged_receiver(
; CHECK: %first = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
; CHECK: %second = call i32 @jeandle.arraylength(ptr addrspace(1) %merged)
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %merged = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %second = call i32 @jeandle.arraylength(ptr addrspace(1) %merged)
  %sum = add i32 %first, %second
  ret i32 %sum
}

define i32 @interior_pointer(ptr addrspace(1) noundef %a) {
; CHECK-LABEL: define i32 @interior_pointer(
; CHECK: %first = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
; CHECK: %second = call i32 @jeandle.arraylength(ptr addrspace(1) %interior)
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) noundef %a)
  %interior = getelementptr i8, ptr addrspace(1) %a, i64 4
  %second = call i32 @jeandle.arraylength(ptr addrspace(1) %interior)
  %sum = add i32 %first, %second
  ret i32 %sum
}

define i32 @unproven_freeze(ptr addrspace(1) %a) {
; CHECK-LABEL: define i32 @unproven_freeze(
; CHECK: %first = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
; CHECK: %second = call i32 @jeandle.arraylength(ptr addrspace(1) %frozen)
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %frozen = freeze ptr addrspace(1) %a
  %second = call i32 @jeandle.arraylength(ptr addrspace(1) %frozen)
  %sum = add i32 %first, %second
  ret i32 %sum
}

; A use of undef may select a different array at each call.
define i32 @undefined_receiver(ptr addrspace(1) %a) {
; CHECK-LABEL: define i32 @undefined_receiver(
; CHECK: %first = call i32 @jeandle.arraylength
; CHECK: %second = call i32 @jeandle.arraylength
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %second = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %sum = add i32 %first, %second
  ret i32 %sum
}

; A null guard does not make an undef value stable for other uses.
define void @undefined_hoist(ptr addrspace(1) %a, i1 %access) {
; CHECK-LABEL: define void @undefined_hoist(
; CHECK: preheader:
; CHECK-NEXT: br label %loop
; CHECK: read:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
entry:
  %nonnull = icmp ne ptr addrspace(1) %a, null
  br i1 %nonnull, label %preheader, label %exit
preheader:
  br label %loop
loop:
  br i1 %access, label %read, label %exit
read:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  br label %loop
exit:
  ret void
}

; A nonnull Object may reach the loop without ever passing the array cast.
define void @conditional_nonnull(ptr addrspace(1) noundef nonnull %a, i1 %access) {
; CHECK-LABEL: define void @conditional_nonnull(
; CHECK: entry:
; CHECK-NEXT: br label %loop
; CHECK: read:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
; CHECK-NEXT: br label %loop
entry:
  br label %loop
loop:
  br i1 %access, label %read, label %exit
read:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  br label %loop
exit:
  ret void
}

declare hotspotcc i1 @jeandle.check_instanceof(ptr noundef nonnull, ptr addrspace(1) noundef nonnull)

define void @dominating_cast(ptr addrspace(1) noundef nonnull %obj, i1 %use) {
; CHECK-LABEL: define void @dominating_cast(
; CHECK: preheader:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
; CHECK-NEXT: br label %loop
entry:
  %array = call hotspotcc i1 @jeandle.check_instanceof(ptr inttoptr (i64 101 to ptr), ptr addrspace(1) %obj)
  br i1 %array, label %preheader, label %exit
preheader:
  br label %loop
loop:
  br i1 %use, label %read, label %exit
read:
  call void @opaque(ptr addrspace(1) %obj)
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %obj)
  br label %loop
exit:
  ret void
}

declare void @consume(i32)

define i32 @selected(ptr addrspace(1) noundef %x, ptr addrspace(1) noundef %y, i1 noundef %pick, i32 noundef %n) {
; CHECK-LABEL: define i32 @selected(
; CHECK: preheader:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
; CHECK: loop:
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: call void @consume(i32 %length)
entry:
  %a = select i1 %pick, ptr addrspace(1) %x, ptr addrspace(1) %y
  %ok = icmp ne ptr addrspace(1) %a, null
  br i1 %ok, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i32 [0, %preheader], [%next, %loop]
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  call void @consume(i32 %length)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %exit
exit:
  ret i32 0
}
define void @wait_for_type(ptr addrspace(1) noundef nonnull %obj, ptr %status, i1 %hasType, i32 %n) {
; CHECK-LABEL: define void @wait_for_type(
; CHECK: entry:
; CHECK-NEXT: br label %outer
; CHECK: wait:
; CHECK: load volatile
; CHECK: read:
; CHECK-NEXT: %len = call i32 @jeandle.arraylength
entry:
  br label %outer
outer:
  %i = phi i32 [0, %entry], [%next, %read]
  br label %wait
wait:
  %observable = load volatile i32, ptr %status
  br i1 %hasType, label %read, label %wait
read:
  %len = call i32 @jeandle.arraylength(ptr addrspace(1) %obj)
  call void @consume(i32 %len)
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, %n
  br i1 %again, label %outer, label %exit
exit:
  ret void
}
!java-method-compilation = !{}

; The same nonnull parameter is read by two conditional loop copies.
; Neither read dominates the other.
define i32 @sibling_lengths(ptr addrspace(1) noundef nonnull "java-klass"="101" %a, i1 noundef %run) {
; CHECK-LABEL: define i32 @sibling_lengths(
; CHECK: entry:
; CHECK: %first = call i32 @jeandle.arraylength
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32
entry:
  br i1 %run, label %read, label %next
read:
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  br label %next
next:
  %x = phi i32 [ %first, %read ], [ 0, %entry ]
  call void @opaque(ptr addrspace(1) %a)
  br i1 %run, label %read2, label %exit
read2:
  %second = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %sum = add i32 %second, %x
  br label %exit
exit:
  %result = phi i32 [ %sum, %read2 ], [ 0, %next ]
  ret i32 %result
}

; A nonnull fact confined to the taken edge must not enable speculation.
define i32 @nullable_siblings(ptr addrspace(1) noundef "java-klass"="101" %a) {
; CHECK-LABEL: define i32 @nullable_siblings(
; CHECK: entry:
; CHECK-NEXT: %run = icmp ne
; CHECK-NEXT: br i1 %run
; CHECK: read:
; CHECK-NEXT: %first = call i32 @jeandle.arraylength
entry:
  %run = icmp ne ptr addrspace(1) %a, null
  br i1 %run, label %read, label %next
read:
  %first = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  br label %next
next:
  %x = phi i32 [ %first, %read ], [ 0, %entry ]
  call void @opaque(ptr addrspace(1) %a)
  br i1 %run, label %read2, label %exit
read2:
  %second = call i32 @jeandle.arraylength(ptr addrspace(1) %a)
  %sum = add i32 %second, %x
  br label %exit
exit:
  %result = phi i32 [ %sum, %read2 ], [ 0, %next ]
  ret i32 %result
}
