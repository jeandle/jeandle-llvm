; RUN: opt -S -verify-each -passes="require<partial-escape-analysis>,partial-escape-transform,instcombine" %s | FileCheck %s

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1)) nounwind "gc-leaf-function"
declare void @sink()
declare i32 @personality(...)

; Both local slots describe the same reconstructed instance and field.
; CHECK-LABEL: @virtual(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: @jeandle.assume_java_type
; CHECK: call void @sink() [ "deopt"(i32 33, i32 33, i64 262156, i64 12345, i32 1, i64 51539607562, i32 %x, i64 524300, i32 0, i64 524300, i32 0) ]
; CHECK: ret i32 %x
define i32 @virtual(i1 %flag, i32 %x) gc "hotspotgc" personality ptr @personality {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 12345 to ptr), i32 16, i1 false)
       to label %body unwind label %eh
body:
  %p = getelementptr i8, ptr addrspace(1) %o, i64 12
  store atomic i32 %x, ptr addrspace(1) %p unordered, align 4
  %alias = call hotspotcc "java-klass"="12345" "java-klass-exact" ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o)
  %which = select i1 %flag, ptr addrspace(1) %alias, ptr addrspace(1) %o
  call void @sink() [ "deopt"(i32 33, i32 33, i64 12, ptr addrspace(1) %which, i64 4294967308, ptr addrspace(1) %alias) ]
  %q = getelementptr i8, ptr addrspace(1) %which, i64 12
  %field = load atomic i32, ptr addrspace(1) %q unordered, align 4
  %same = icmp eq ptr addrspace(1) %alias, %o
  %result = select i1 %same, i32 %field, i32 -1
  ret i32 %result
eh:
  %ex = landingpad i64 cleanup
  resume i64 %ex
}

; A live marker retains its local narrowing fact on the materialized value.
; CHECK-LABEL: @publish(
; CHECK: %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; CHECK: %alias = call hotspotcc "java-klass"="12345" ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o)
; CHECK: ret ptr addrspace(1) %alias
; CHECK: plain:
; CHECK-NEXT: ret ptr addrspace(1) %o
define ptr addrspace(1) @publish(i1 %narrow) gc "hotspotgc" personality ptr @personality {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 12345 to ptr), i32 16, i1 false)
       to label %body unwind label %eh
body:
  br i1 %narrow, label %typed, label %plain
typed:
  %alias = call hotspotcc "java-klass"="12345" ptr addrspace(1) @jeandle.assume_java_type(ptr addrspace(1) %o)
  ret ptr addrspace(1) %alias
plain:
  ret ptr addrspace(1) %o
eh:
  %ex = landingpad i64 cleanup
  resume i64 %ex
}

!java-method-compilation = !{}
