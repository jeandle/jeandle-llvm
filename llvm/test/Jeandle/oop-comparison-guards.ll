; RUN: opt -passes=jeandle-oop-comparisons -verify-each -S %s | FileCheck %s --check-prefix=ZERO
; RUN: sed 's/^!0 = !{i1 true, i1 true}/!0 = !{i1 true, i1 false}/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefix=BASE
; RUN: sed 's/^!java-method-compilation = !{!0}/!java-method-compilation = !{!1}/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefix=ZERO

; A null guard keeps its wide comparison while the machine pass can still
; turn the access behind it into the faulting check: that form has no test
; at all. Where the machine pass finds no access, the explicit test of the
; wide value costs what a narrow one costs once the reference is decoded for
; the access, so a zero heap base changes nothing there either. With a heap
; base register the null-safe decode costs several instructions on every
; path: the guard then compares the narrow value, and the decode follows the
; test.

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare void @poll()
declare i32 @llvm.experimental.deoptimize.i32(...)

define i32 @guard_load(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_load(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-LABEL: @guard_load(
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; A call comes before the access.
define i32 @guard_after_call(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_after_call(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp eq ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; ZERO: read:
; ZERO-NEXT: call void @poll()
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-LABEL: @guard_after_call(
; BASE-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: call void @poll()
; BASE-NEXT: %v = load i32, ptr addrspace(1) %w
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %read, !make.implicit !2
read:
  call void @poll()
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; No access needs the decoded reference: the decode goes away, and the frame
; state of the guard takes the narrow value.
define i32 @guard_no_access(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_no_access(
; ZERO-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; ZERO-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; ZERO: fail:
; ZERO-NEXT: call i32 (...) @llvm.experimental.deoptimize.i32() #{{[0-9]+}} [ "deopt"(i64 0, i32 5, i32 5, i64 16, ptr addrspace(3) %n) ]
; BASE-LABEL: @guard_no_access(
; BASE-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %fail, label %read, !make.implicit !{{[0-9]+}}
; BASE: fail:
; BASE-NEXT: call i32 (...) @llvm.experimental.deoptimize.i32() #{{[0-9]+}} [ "deopt"(i64 0, i32 5, i32 5, i64 16, ptr addrspace(3) %n) ]
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %read, !make.implicit !2
read:
  ret i32 7
fail:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32() #1 [ "deopt"(i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %w) ]
  ret i32 %d
}

; The access lies in a later block that the non-null successor dominates.
define i32 @guard_far_access(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_far_access(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp ne ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; ZERO: use:
; ZERO-NEXT: %v = load i32, ptr addrspace(1) %w
; BASE-LABEL: @guard_far_access(
; BASE-NEXT: %test = icmp ne ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %read, label %fail, !make.implicit !{{[0-9]+}}
; BASE: read:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp ne ptr addrspace(1) %w, null
  br i1 %test, label %read, label %fail, !make.implicit !2
read:
  br label %use
use:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; The decoded reference reaches the access from a second path. Its wide form
; stays where both paths can use it.
define i32 @guard_shared_join(ptr addrspace(3) %n, i32 %k) #0 {
; ZERO-LABEL: @guard_shared_join(
; ZERO: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO: %test = icmp eq ptr addrspace(1) %w, null
; BASE-LABEL: @guard_shared_join(
; BASE: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE: %test = icmp eq ptr addrspace(1) %w, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %first = icmp eq i32 %k, 0
  br i1 %first, label %guard, label %join
guard:
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %read, !make.implicit !2
read:
  br label %join
fail:
  ret i32 0
join:
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
}

; A JavaOp of the last lowering phase precedes the access. It is expanded
; in place, so the access stays behind the guard and the guard stays wide.
define hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n) nounwind "gc-leaf-function" "lower-phase"="9" {
  %p = ptrtoint ptr addrspace(3) %n to i32
  %q = zext i32 %p to i64
  %s = shl i64 %q, 3
  %w = inttoptr i64 %s to ptr addrspace(1)
  ret ptr addrspace(1) %w
}

define i32 @guard_javaop(ptr addrspace(3) %n, ptr addrspace(3) %m) #0 {
; ZERO-LABEL: @guard_javaop(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp eq ptr addrspace(1) %w, null
; BASE-LABEL: @guard_javaop(
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: %test = icmp eq ptr addrspace(1) %w, null
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %read, !make.implicit !2
read:
  %m.wide = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %m)
  %v = load i32, ptr addrspace(1) %w
  ret i32 %v
fail:
  ret i32 0
}

; A JavaOp with control flow precedes the access: the barrier of a reference
; store has this shape.
define hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %addr) nounwind "gc-leaf-function" "lower-phase"="9" {
entry:
  %empty = icmp eq ptr addrspace(1) %addr, null
  br i1 %empty, label %done, label %slow
done:
  ret void
slow:
  ret void
}

define i32 @guard_barrier(ptr addrspace(3) %n) #0 {
; ZERO-LABEL: @guard_barrier(
; ZERO-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; ZERO-NEXT: %test = icmp eq ptr addrspace(1) %w, null
; ZERO-NEXT: br i1 %test, label %fail, label %write, !make.implicit !{{[0-9]+}}
; ZERO: write:
; ZERO-NEXT: call hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %w)
; BASE-LABEL: @guard_barrier(
; BASE-NEXT: %test = icmp eq ptr addrspace(3) %n, null
; BASE-NEXT: br i1 %test, label %fail, label %write, !make.implicit !{{[0-9]+}}
; BASE: write:
; BASE-NEXT: %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
; BASE-NEXT: call hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %w)
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %test = icmp eq ptr addrspace(1) %w, null
  br i1 %test, label %fail, label %write, !make.implicit !2
write:
  call hotspotcc void @jeandle.pre_barrier(ptr addrspace(1) %w)
  store i32 1, ptr addrspace(1) %w
  ret i32 1
fail:
  ret i32 0
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
attributes #1 = { "jeandle-implicit-null-check" }

; The compilation record: references are compressed, the heap base is zero.
!java-method-compilation = !{!0}
!0 = !{i1 true, i1 true}
; An older record without the heap-base flag.
!1 = !{i1 true}
!2 = !{}
