; RUN: opt -passes=expand-narrow-oop-cast -verify-each -S %s | FileCheck %s

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
declare hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3)) nounwind "gc-leaf-function"
declare hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1)) nounwind "gc-leaf-function"
declare void @effect(ptr addrspace(1))

; Expand the casts and keep each comparison on its decoded object.
define void @forward(ptr addrspace(3) noundef %first, ptr %slot) #0 {
; CHECK-LABEL: define void @forward(
; CHECK: [[FIRST:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %first)
; CHECK: icmp eq ptr addrspace(1) [[FIRST]], null
; CHECK: call void @effect
; CHECK: [[NEXT:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %next)
; CHECK: icmp eq ptr addrspace(1) [[NEXT]], null
entry:
  %wide.first = addrspacecast ptr addrspace(3) %first to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %wide.first, null
  br i1 %empty, label %exit, label %loop
loop:
  %narrow = phi ptr addrspace(3) [ %first, %entry ], [ %next, %body ]
  %wide = phi ptr addrspace(1) [ %wide.first, %entry ], [ %wide.next, %body ]
  %element = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %redundant = icmp eq ptr addrspace(1) %element, null
  br i1 %redundant, label %fail, label %body
body:
  call void @effect(ptr addrspace(1) %wide)
  %next = load atomic ptr addrspace(3), ptr %slot unordered, align 4
  %wide.next = addrspacecast ptr addrspace(3) %next to ptr addrspace(1)
  %done = icmp eq ptr addrspace(1) %wide.next, null
  br i1 %done, label %exit, label %loop
fail:
  call void @effect(ptr addrspace(1) null)
  ret void
exit:
  ret void
}

; A fresh reload needs its own decoded value.
define i1 @fresh_reload(ptr %slot) #0 {
; CHECK-LABEL: define i1 @fresh_reload(
; CHECK: %first = load atomic
; CHECK: [[P:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %first)
; CHECK: icmp eq ptr addrspace(1) [[P]], null
; CHECK: %second = load atomic
; CHECK: [[Q:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.decode_heap_oop(ptr addrspace(3) %second)
; CHECK: icmp ne ptr addrspace(1) null, [[Q]]
entry:
  %first = load atomic ptr addrspace(3), ptr %slot unordered, align 4
  %wide.first = addrspacecast ptr addrspace(3) %first to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %wide.first, null
  br i1 %empty, label %exit, label %body
body:
  %second = load atomic ptr addrspace(3), ptr %slot unordered, align 4
  %wide.second = addrspacecast ptr addrspace(3) %second to ptr addrspace(1)
  %different = icmp ne ptr addrspace(1) null, %wide.second
  ret i1 %different
exit:
  ret i1 false
}

define i1 @other_address_space(ptr addrspace(4) %p) #0 {
; CHECK-LABEL: define i1 @other_address_space(
; CHECK: addrspacecast ptr addrspace(4) %p to ptr addrspace(1)
; CHECK: icmp eq ptr addrspace(1) %wide, null
  %wide = addrspacecast ptr addrspace(4) %p to ptr addrspace(1)
  %empty = icmp eq ptr addrspace(1) %wide, null
  ret i1 %empty
}

attributes #0 = { "java-method"="0" "use-compressed-oops" }
!java-method-compilation = !{}

@oop_handle_42 = external global ptr addrspace(1)
declare void @consume(ptr addrspace(3), ptr addrspace(3), ptr addrspace(3))

define void @nonliteral_inputs() #0 {
; CHECK-LABEL: @nonliteral_inputs(
; CHECK: %obj = load ptr addrspace(1), ptr @oop_handle_42
; CHECK-NEXT: [[N:%.*]] = call hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) %obj)
; CHECK-NEXT: [[U:%.*]] = call hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) undef)
; CHECK-NEXT: [[P:%.*]] = call hotspotcc ptr addrspace(3) @jeandle.encode_heap_oop(ptr addrspace(1) poison)
; CHECK-NEXT: call void @consume(ptr addrspace(3) [[N]], ptr addrspace(3) [[U]], ptr addrspace(3) [[P]])
  %obj = load ptr addrspace(1), ptr @oop_handle_42
  %n = addrspacecast ptr addrspace(1) %obj to ptr addrspace(3)
  %u = addrspacecast ptr addrspace(1) undef to ptr addrspace(3)
  %p = addrspacecast ptr addrspace(1) poison to ptr addrspace(3)
  call void @consume(ptr addrspace(3) %n, ptr addrspace(3) %u, ptr addrspace(3) %p)
  ret void
}
