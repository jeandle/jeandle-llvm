; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes=gvn -S %s | FileCheck %s
; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes='early-cse<memssa>' -S %s | FileCheck %s
; Unsupported contracts and unproven location provenance must not forward loads.

declare hotspotcc void @barrier(ptr addrspace(1)) #0
declare hotspotcc void @missing(ptr addrspace(1)) nounwind "gc-leaf-function"
declare hotspotcc void @unknown_value(ptr addrspace(1)) nounwind "gc-leaf-function" "jeandle-java-heap-write"="maybe"
declare hotspotcc void @nonleaf(ptr addrspace(1)) nounwind "jeandle-java-heap-write"="none"
declare hotspotcc void @maythrow(ptr addrspace(1)) "gc-leaf-function" "jeandle-java-heap-write"="none"
declare void @wrong_cc(ptr addrspace(1)) #0
declare hotspotcc i32 @wrong_return(ptr addrspace(1)) #0
declare hotspotcc void @wrong_param(ptr) #0
declare hotspotcc void @vararg(ptr addrspace(1), ...) #0
declare hotspotcc void @zero_args() #0
declare hotspotcc void @three_args(ptr addrspace(1), ptr addrspace(1), ptr addrspace(1)) #0

; CHECK-LABEL: @case_missing_attribute(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_missing_attribute(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @missing(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_unknown_attribute(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_unknown_attribute(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @unknown_value(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_callsite_only(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_callsite_only(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @missing(ptr addrspace(1) %holder) #0
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_nonleaf(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_nonleaf(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @nonleaf(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_maythrow(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_maythrow(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @maythrow(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_wrong_cc(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_wrong_cc(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call void @wrong_cc(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_wrong_return(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_wrong_return(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %unused = call hotspotcc i32 @wrong_return(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_wrong_param(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_wrong_param(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @wrong_param(ptr null)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_vararg(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_vararg(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void (ptr addrspace(1), ...) @vararg(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_zero_args(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_zero_args(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @zero_args()
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_three_args(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_three_args(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @three_args(ptr addrspace(1) %holder, ptr addrspace(1) %holder, ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_indirect(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_indirect(ptr addrspace(1) "java-klass"="1" %holder, ptr %fn) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void %fn(ptr addrspace(1) %holder) #0
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_deopt_bundle(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_deopt_bundle(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder) [ "deopt"(i32 0) ]
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_unknown_bundle(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_unknown_bundle(ptr addrspace(1) "java-klass"="1" %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder) [ "unknown"() ]
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_native(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_native(ptr addrspace(1) "java-klass"="1" %holder, ptr %raw) #1 {

  %before = load atomic i32, ptr %raw unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr %raw unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_tls(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_tls(ptr addrspace(1) "java-klass"="1" %holder, ptr addrspace(2) %tls) #1 {

  %before = load atomic i32, ptr addrspace(2) %tls unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(2) %tls unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_narrow_location(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_narrow_location(ptr addrspace(1) "java-klass"="1" %holder, ptr addrspace(3) %narrow) #1 {

  %before = load atomic i32, ptr addrspace(3) %narrow unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(3) %narrow unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_untyped_root(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_untyped_root(ptr addrspace(1) %holder) #1 {

  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_raw_inttoptr(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_raw_inttoptr(ptr addrspace(1) "java-klass"="1" %holder, i64 %address) #1 {
  %raw = inttoptr i64 %address to ptr addrspace(1)
  %before = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_native_cast(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_native_cast(ptr addrspace(1) "java-klass"="1" %holder, ptr %native) #1 {
  %raw = addrspacecast ptr %native to ptr addrspace(1)
  %before = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_noninbounds(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_noninbounds(ptr addrspace(1) "java-klass"="1" %holder, i64 %offset) #1 {
  %raw = getelementptr i8, ptr addrspace(1) %holder, i64 %offset
  %before = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_loaded_root(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_loaded_root(ptr addrspace(1) "java-klass"="1" %holder, ptr %native) #1 {
  %raw = load ptr addrspace(1), ptr %native
  %before = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_select_root(
; CHECK: %before = load atomic i32
; CHECK: call {{.*}}
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_select_root(ptr addrspace(1) "java-klass"="1" %holder, ptr addrspace(1) "java-klass"="1" %other, i1 %choose) #1 {
  %raw = select i1 %choose, ptr addrspace(1) %holder, ptr addrspace(1) %other
  %before = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %raw unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_non_java_function(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @barrier
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_non_java_function(ptr addrspace(1) "java-klass"="1" %holder) {
  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_zero_klass(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @barrier
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_zero_klass(ptr addrspace(1) "java-klass"="0" %holder) #1 {
  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_invalid_klass(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @barrier
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @case_invalid_klass(ptr addrspace(1) "java-klass"="not-a-klass" %holder) #1 {
  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @case_non_java_cc(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @barrier
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define i32 @case_non_java_cc(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @barrier(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

attributes #0 = { nounwind "gc-leaf-function" "jeandle-java-heap-write"="none" }
attributes #1 = { "java-method"="1" }
