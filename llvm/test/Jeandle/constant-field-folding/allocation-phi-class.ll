; RUN: opt -S -verify-each -passes=constant-field-folding -jeandle-vm-callback-log=%S/Inputs/class-mirror-getclass-compare.cblog %s | FileCheck %s

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr @jeandle.load_klass(ptr addrspace(1))
declare hotspotcc ptr addrspace(1) @jeandle.get_class(ptr addrspace(1))
declare hotspotcc ptr addrspace(1) @jeandle.klass_mirror(ptr) nounwind "gc-leaf-function"
declare void @safepoint()
declare i32 @personality(...)

; The allocation identity is still observable independently at the safepoint.
; Mirror access stays on the normal continuation following that safepoint.
; CHECK-LABEL: @mirror(
; CHECK: %obj = phi ptr addrspace(1) [ %a, %left ], [ %b, %right ]
; CHECK: [[KL:%.*]] = phi ptr [ inttoptr (i64 100 to ptr), %left ], [ inttoptr (i64 200 to ptr), %right ]
; CHECK: call void @safepoint() [ "deopt"(i32 7, i32 7, i64 12, ptr addrspace(1) %obj) ]
; CHECK-NEXT: [[M:%.*]] = call hotspotcc "java-klass"="300" "java-klass-exact" ptr addrspace(1) @jeandle.klass_mirror(ptr [[KL]])
; CHECK-NEXT: ret ptr addrspace(1) [[M]]
define ptr addrspace(1) @mirror(i1 %c) gc "hotspotgc" personality ptr @personality {
entry:
  br i1 %c, label %left, label %right
left:
  %a = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
       to label %merge unwind label %eh
right:
  %b = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 200 to ptr), i32 16, i1 false)
       to label %merge unwind label %eh
merge:
  %obj = phi ptr addrspace(1) [ %a, %left ], [ %b, %right ]
  call void @safepoint() [ "deopt"(i32 7, i32 7, i64 12, ptr addrspace(1) %obj) ]
  %m = call hotspotcc "java-klass"="300" "java-klass-exact" ptr addrspace(1) @jeandle.get_class(ptr addrspace(1) %obj)
  ret ptr addrspace(1) %m
eh:
  %ex = landingpad i64 cleanup
  resume i64 %ex
}

; CHECK-LABEL: @klass(
; CHECK: [[K:%.*]] = select i1 %c, ptr inttoptr (i64 100 to ptr), ptr inttoptr (i64 200 to ptr)
; CHECK: ret ptr [[K]]
define ptr @klass(i1 %c) {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 200 to ptr), i32 16, i1 false)
  %obj = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %k = call hotspotcc ptr @jeandle.load_klass(ptr addrspace(1) %obj)
  ret ptr %k
}

; CHECK-LABEL: @maybe_null(
; CHECK: call hotspotcc ptr addrspace(1) @jeandle.get_class(ptr addrspace(1) %obj)
define ptr addrspace(1) @maybe_null(i1 %c) {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
  %obj = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) null
  %m = call hotspotcc ptr addrspace(1) @jeandle.get_class(ptr addrspace(1) %obj)
  ret ptr addrspace(1) %m
}

; A loop-carried merge projects each allocation's Klass. The property PHIs
; sit where the receiver PHIs sit.
; CHECK-LABEL: @loop_klass(
; CHECK: %[[KL:.*]] = phi ptr [ inttoptr (i64 300 to ptr), %entry ], [ %[[INNER:.*]], %latch ]
; CHECK: %[[INNER]] = phi ptr [ inttoptr (i64 100 to ptr), %left ], [ inttoptr (i64 200 to ptr), %right ]
; CHECK-NOT: @jeandle.load_klass
; CHECK: ret ptr %[[KL]]
define ptr @loop_klass(i1 %c, i1 %more) {
entry:
  %c0 = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 300 to ptr), i32 16, i1 false)
  br label %header
header:
  %obj = phi ptr addrspace(1) [ %c0, %entry ], [ %merged, %latch ]
  br i1 %more, label %body, label %exit
body:
  br i1 %c, label %left, label %right
left:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
  br label %merge
right:
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 200 to ptr), i32 16, i1 false)
  br label %merge
merge:
  %merged = phi ptr addrspace(1) [ %a, %left ], [ %b, %right ]
  br label %latch
latch:
  br label %header
exit:
  %k = call hotspotcc ptr @jeandle.load_klass(ptr addrspace(1) %obj)
  ret ptr %k
}

; Equal Klasses around a loop-carried cycle stay a single value. The
; receiver's own PHIs of references remain; no Klass PHI is created.
; CHECK-LABEL: @loop_klass_uniform(
; CHECK-NOT: = phi ptr [
; CHECK-NOT: @jeandle.load_klass
; CHECK: ret ptr inttoptr (i64 100 to ptr)
define ptr @loop_klass_uniform(i1 %c, i1 %more) {
entry:
  %c0 = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
  br label %header
header:
  %obj = phi ptr addrspace(1) [ %c0, %entry ], [ %merged, %latch ]
  br i1 %more, label %body, label %exit
body:
  br i1 %c, label %left, label %right
left:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
  br label %merge
right:
  br label %merge
merge:
  %merged = phi ptr addrspace(1) [ %a, %left ], [ %obj, %right ]
  br label %latch
latch:
  br label %header
exit:
  %k = call hotspotcc ptr @jeandle.load_klass(ptr addrspace(1) %obj)
  ret ptr %k
}

; CHECK-LABEL: @uniform_select_cycle(
; CHECK-NOT: allocation.property
; CHECK-NOT: @jeandle.load_klass
; CHECK: ret ptr inttoptr (i64 100 to ptr)
define ptr @uniform_select_cycle(i1 %c, i1 %more) {
entry:
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
  br label %loop
loop:
  %obj = phi ptr addrspace(1) [ %a, %entry ], [ %next, %loop ]
  %next = select i1 %c, ptr addrspace(1) %obj, ptr addrspace(1) %b
  br i1 %more, label %loop, label %exit
exit:
  %k = call hotspotcc ptr @jeandle.load_klass(ptr addrspace(1) %obj)
  ret ptr %k
}

; All queries share the projected metadata. Each mirror read remains at
; its own query, even across a safepoint that can move the mirror.
declare void @use(ptr, ptr addrspace(1))
; CHECK-LABEL: @shared_projection(
; CHECK: [[K:%.*]] = select i1 %c, ptr inttoptr (i64 100 to ptr), ptr inttoptr (i64 200 to ptr)
; CHECK-NEXT: %obj = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
; CHECK-NEXT: [[M1:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.klass_mirror(ptr [[K]])
; CHECK-NEXT: call void @use(ptr [[K]], ptr addrspace(1) [[M1]])
; CHECK-NEXT: call void @safepoint()
; CHECK-NEXT: [[M2:%.*]] = call hotspotcc ptr addrspace(1) @jeandle.klass_mirror(ptr [[K]])
; CHECK-NEXT: call void @use(ptr [[K]], ptr addrspace(1) [[M2]])
define void @shared_projection(i1 %c) {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 100 to ptr), i32 16, i1 false)
  %b = call hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 200 to ptr), i32 16, i1 false)
  %obj = select i1 %c, ptr addrspace(1) %a, ptr addrspace(1) %b
  %k1 = call hotspotcc ptr @jeandle.load_klass(ptr addrspace(1) %obj)
  %m1 = call hotspotcc ptr addrspace(1) @jeandle.get_class(ptr addrspace(1) %obj)
  call void @use(ptr %k1, ptr addrspace(1) %m1)
  call void @safepoint()
  %k2 = call hotspotcc ptr @jeandle.load_klass(ptr addrspace(1) %obj)
  %m2 = call hotspotcc ptr addrspace(1) @jeandle.get_class(ptr addrspace(1) %obj)
  call void @use(ptr %k2, ptr addrspace(1) %m2)
  ret void
}

!java-method-compilation = !{}
