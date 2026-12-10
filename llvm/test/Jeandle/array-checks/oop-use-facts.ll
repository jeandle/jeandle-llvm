; RUN: opt -passes=jeandle-null-check-elimination -verify-each -S %s | FileCheck %s --check-prefix=RAW
; RUN: %python -c "print('  call void @see(ptr addrspace(1) %other)\n' * 128, end='')" > %t.calls
; RUN: %python -c "print('  call void @observe(ptr addrspace(3) %first)\n' * 128, end='')" > %t.converted
; RUN: sed -e '/^; INSERT-USES/r %t.calls' -e '/^; INSERT-CONVERTED/r %t.converted' %s | opt -passes='function(jeandle-null-check-elimination,instsimplify,simplifycfg,dce)' -verify-each -S | FileCheck %s --check-prefix=BUDGET
; RUN: opt -passes='function(jeandle-null-check-elimination,instsimplify)' -verify-each -S %s | FileCheck %s

declare void @observe(ptr addrspace(3))
declare hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3)) #1
declare hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1)) #1

define ptr addrspace(1) @roundtrip(ptr addrspace(1) noundef %w) #0 {
; CHECK-LABEL: @roundtrip(
; CHECK: call void @observe(ptr addrspace(3) %n)
; CHECK: empty:
; CHECK: call void @observe(ptr addrspace(3) null)
; CHECK: ret ptr addrspace(1) null
  %n = call hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) %w)
  call void @observe(ptr addrspace(3) %n)
  %cmp = icmp eq ptr addrspace(1) %w, null
  br i1 %cmp, label %empty, label %other
empty:
  %r = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n)
  call void @observe(ptr addrspace(3) %n)
  ret ptr addrspace(1) %r
other:
  ret ptr addrspace(1) %w
}

define i1 @carried(ptr %slot) #0 {
; CHECK-LABEL: @carried(
; CHECK: %again = icmp eq ptr addrspace(1) %previous, null
  br label %loop
loop:
  %previous = phi ptr addrspace(1) [ null, %0 ], [ %current, %loop ]
  %current = load atomic ptr addrspace(1), ptr %slot monotonic, align 8, !noundef !0
  %done = icmp eq ptr addrspace(1) %current, null
  br i1 %done, label %exit, label %loop
exit:
  %again = icmp eq ptr addrspace(1) %previous, null
  ret i1 %again
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
attributes #1 = { nounwind "gc-leaf-function" "lower-phase"="9" }
!java-method-compilation = !{}
!0 = !{}

define i1 @incoming(ptr addrspace(1) noundef %w, i1 noundef %skip) #0 {
; CHECK-LABEL: @incoming(
; CHECK: ret i1 true
entry:
  %n = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  %empty = icmp eq ptr addrspace(1) %w, null
  br i1 %skip, label %join, label %test
test:
  br i1 %empty, label %join, label %other
join:
  %merged = phi ptr addrspace(3) [ null, %entry ], [ %n, %test ]
  %decoded = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %merged)
  %again = icmp eq ptr addrspace(1) %decoded, null
  ret i1 %again
other:
  ret i1 false
}

define ptr addrspace(3) @select_arm(ptr addrspace(1) noundef %w, ptr addrspace(3) noundef %other) #0 {
; CHECK-LABEL: @select_arm(
; CHECK: select i1 %empty, ptr addrspace(3) null, ptr addrspace(3) %other
  %n = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  %empty = icmp eq ptr addrspace(1) %w, null
  %merged = select i1 %empty, ptr addrspace(3) %n, ptr addrspace(3) %other
  ret ptr addrspace(3) %merged
}

define ptr addrspace(3) @widened_failure(ptr addrspace(1) noundef %w, i1 noundef %bounds) #0 {
; CHECK-LABEL: @widened_failure(
; CHECK: fail:
; CHECK: ret ptr addrspace(3) %n
  %n = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  %present = icmp ne ptr addrspace(1) %w, null
  %all = and i1 %present, %bounds
  br i1 %all, label %success, label %fail
fail:
  ret ptr addrspace(3) %n
success:
  ret ptr addrspace(3) null
}

define i1 @nonnull_decode(ptr addrspace(3) noundef %n) #0 {
; CHECK-LABEL: @nonnull_decode(
; CHECK: yes:
; CHECK: ret i1 true
  %present = icmp ne ptr addrspace(3) %n, null
  br i1 %present, label %yes, label %no
yes:
  %w = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %n)
  %again = icmp ne ptr addrspace(1) %w, null
  ret i1 %again
no:
  ret i1 false
}

; Neither an independently reloaded reference nor an interior heap address
; inherits the guard on the first reference.
define void @unrelated(ptr addrspace(1) noundef %slot) #0 {
; RAW-LABEL: @unrelated(
; RAW: call void @observe(ptr addrspace(3) %encoded.reload)
; RAW: call void @observe(ptr addrspace(3) %encoded.offset)
  %first = load atomic ptr addrspace(1), ptr addrspace(1) %slot monotonic, align 8, !noundef !0
  %empty = icmp eq ptr addrspace(1) %first, null
  br i1 %empty, label %guarded, label %exit
guarded:
  %second = load atomic ptr addrspace(1), ptr addrspace(1) %slot monotonic, align 8, !noundef !0
  %encoded.reload = addrspacecast ptr addrspace(1) %second to ptr addrspace(3)
  %offset = getelementptr i8, ptr addrspace(1) %first, i64 16
  %encoded.offset = addrspacecast ptr addrspace(1) %offset to ptr addrspace(3)
  call void @observe(ptr addrspace(3) %encoded.reload)
  call void @observe(ptr addrspace(3) %encoded.offset)
  br label %exit
exit:
  ret void
}

define void @undefined() #0 {
; RAW-LABEL: @undefined(
; RAW: call void @observe(ptr addrspace(3) %f)
  %f = freeze ptr addrspace(3) poison
  call void @observe(ptr addrspace(3) %f)
  ret void
}

define ptr addrspace(3) @latches(ptr addrspace(1) noundef %w, i1 noundef %a, i1 noundef %b) #0 {
; RAW-LABEL: @latches(
; RAW: exit:
; RAW: ret ptr addrspace(3) %p
entry:
  %n = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  br label %loop
loop:
  %p = phi ptr addrspace(3) [ null, %entry ], [ null, %left ], [ %n, %right ]
  br i1 %a, label %left, label %choose
left:
  br label %loop
choose:
  br i1 %b, label %right, label %exit
right:
  br label %loop
exit:
  ret ptr addrspace(3) %p
}

; The guard on each PHI predecessor proves that its incoming reference is
; nonnull, including the new value read on the loop backedge.
define i1 @forward_heap(ptr addrspace(3) noundef %first, ptr addrspace(1) noundef %slot) #0 {
; RAW-LABEL: @forward_heap(
; RAW: call void @record(i1 true)
entry:
  %start = icmp ne ptr addrspace(3) %first, null
  br i1 %start, label %loop, label %exit
loop:
  %p = phi ptr addrspace(3) [ %first, %entry ], [ %next, %loop ]
  %w = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %p)
  %ok = icmp ne ptr addrspace(1) %w, null
  call void @record(i1 %ok)
  %next = load atomic ptr addrspace(3), ptr addrspace(1) %slot monotonic, align 4, !noundef !0
  %again = icmp ne ptr addrspace(3) %next, null
  br i1 %again, label %loop, label %exit
exit:
  ret i1 true
}

declare void @record(i1)

; A byval argument changes what address reaches the callee.
define ptr addrspace(1) @wrong_call_abi(ptr addrspace(3) noundef %n) #0 {
; RAW-LABEL: @wrong_call_abi(
; RAW: ret ptr addrspace(1) %w
  %empty = icmp eq ptr addrspace(3) %n, null
  br i1 %empty, label %yes, label %no
yes:
  %w = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) byval(i8) %n)
  ret ptr addrspace(1) %w
no:
  ret ptr addrspace(1) null
}

declare void @see(ptr addrspace(1))

define ptr addrspace(3) @use_budget(ptr addrspace(1) noundef %arg, ptr addrspace(1) %other) #0 {
; BUDGET-LABEL: @use_budget(
; BUDGET: call void @see(ptr addrspace(1) %other)
; BUDGET-NOT: addrspacecast
; BUDGET: ret ptr addrspace(3) null
entry:
; INSERT-USES
  %n = addrspacecast ptr addrspace(1) %arg to ptr addrspace(3)
  %zero = icmp eq ptr addrspace(1) %arg, null
  br i1 %zero, label %yes, label %no
yes:
  ret ptr addrspace(3) %n
no:
  ret ptr addrspace(3) null
}

define ptr addrspace(3) @conversion_budget(ptr addrspace(1) noundef %arg, ptr addrspace(1) %other) #0 {
; BUDGET-LABEL: @conversion_budget(
; BUDGET: call void @observe(ptr addrspace(3) %first)
; BUDGET-NOT: addrspacecast
; BUDGET: ret ptr addrspace(3) null
entry:
  %first = addrspacecast ptr addrspace(1) %other to ptr addrspace(3)
; INSERT-CONVERTED
  %second = addrspacecast ptr addrspace(1) %arg to ptr addrspace(3)
  %zero = icmp eq ptr addrspace(1) %arg, null
  br i1 %zero, label %yes, label %no
yes:
  ret ptr addrspace(3) %second
no:
  ret ptr addrspace(3) null
}
