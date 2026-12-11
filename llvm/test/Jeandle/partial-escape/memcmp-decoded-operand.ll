; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform,instcombine,simplifycfg' -jeandle-vm-callback-log=%S/Inputs/primitive-copy-windows.cblog %s | FileCheck %s

; With compressed oops a reference loaded from the heap reaches a comparison
; as a narrow reference plus its decode. The decode names the same heap object
; as the load behind it, so it is an admissible concrete comparison operand.
; The narrow reference is 32 bits wide, as in a module compiled with
; compressed oops.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)

; CHECK-LABEL: define i32 @decoded_second(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.memcmp(
; CHECK: load i16, ptr addrspace(1)
; CHECK: ret i32
define i32 @decoded_second(ptr addrspace(1) %holder) gc "hotspotgc" {
entry:
  %slot = getelementptr i8, ptr addrspace(1) %holder, i64 16
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %real = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %q = getelementptr i8, ptr addrspace(1) %real, i64 16
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store atomic i8 7, ptr addrspace(1) %p unordered, align 1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 2)
  ret i32 %r
}

; CHECK-LABEL: define i32 @decoded_first(
; CHECK-NOT: @jeandle.new_array
; CHECK-NOT: @jeandle.memcmp(
; CHECK: load i16, ptr addrspace(1)
; CHECK: ret i32
define i32 @decoded_first(ptr addrspace(1) %holder) gc "hotspotgc" {
entry:
  %slot = getelementptr i8, ptr addrspace(1) %holder, i64 16
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %real = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %q = getelementptr i8, ptr addrspace(1) %real, i64 16
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store atomic i8 7, ptr addrspace(1) %p unordered, align 1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %q, ptr addrspace(1) %p, i64 2)
  ret i32 %r
}

; A merge of narrow references does not establish a concrete operand.
; CHECK-LABEL: define i32 @decoded_merge(
; CHECK: @jeandle.new_array
; CHECK: call hotspotcc i32 @jeandle.memcmp(
; CHECK: ret i32
define i32 @decoded_merge(ptr addrspace(1) %holder, i1 %flag) gc "hotspotgc" {
entry:
  %first = getelementptr i8, ptr addrspace(1) %holder, i64 16
  %narrow1 = load atomic ptr addrspace(3), ptr addrspace(1) %first unordered, align 4
  %second = getelementptr i8, ptr addrspace(1) %holder, i64 20
  %narrow2 = load atomic ptr addrspace(3), ptr addrspace(1) %second unordered, align 4
  br i1 %flag, label %left, label %right
left:
  br label %merge
right:
  br label %merge
merge:
  %merged = phi ptr addrspace(3) [ %narrow1, %left ], [ %narrow2, %right ]
  %real = addrspacecast ptr addrspace(3) %merged to ptr addrspace(1)
  %q = getelementptr i8, ptr addrspace(1) %real, i64 16
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store atomic i8 7, ptr addrspace(1) %p unordered, align 1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 2)
  ret i32 %r
}

; A decoded load that carries a scalar alias. The narrow load reads the
; reference element of a virtual Object[] and is folded to the stored value,
; which records a scalar alias for the load. An alias may hide an allocation
; whose stores were eliminated, so the decoded operand is not concrete: the
; call stays, and the virtual array it compares stays with it. The holder
; stays virtual.
; CHECK-LABEL: define i32 @decoded_alias(
; CHECK-NOT: load
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.new_array
; CHECK-NOT: load
; CHECK-NOT: @jeandle.new_array
; CHECK: call hotspotcc i32 @jeandle.memcmp(
; CHECK-NOT: load
; CHECK: ret i32
define i32 @decoded_alias(ptr addrspace(1) %held) gc "hotspotgc" {
entry:
  %holder = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10003 to ptr), i32 1, i32 20, i32 16, i32 100, i1 false, i1 false)
  %slot = getelementptr i8, ptr addrspace(1) %holder, i64 16
  %stored = addrspacecast ptr addrspace(1) %held to ptr addrspace(3)
  store atomic ptr addrspace(3) %stored, ptr addrspace(1) %slot unordered, align 4
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %real = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %q = getelementptr i8, ptr addrspace(1) %real, i64 16
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 2, i32 24, i32 16, i32 100, i1 false, i1 false)
  %p = getelementptr i8, ptr addrspace(1) %a, i64 16
  store atomic i8 7, ptr addrspace(1) %p unordered, align 1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p, ptr addrspace(1) %q, i64 2)
  ret i32 %r
}

!java-method-compilation = !{}
