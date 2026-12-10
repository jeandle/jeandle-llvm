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

!java-method-compilation = !{}
