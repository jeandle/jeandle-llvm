; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes=gvn -S %s | FileCheck %s
; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes='early-cse<memssa>' -S %s | FileCheck %s
; RUN: opt -verify-each -aa-pipeline=basic-aa -passes=gvn -S %s | FileCheck %s --check-prefix=BASE
; RUN: opt -verify-each -passes=gvn -S %s | FileCheck %s --check-prefix=BASE
;
; Ordinary Java fields are unordered, including their reference stores. The
; opaque collector calls must remain, but do not overwrite the disjoint count.

declare hotspotcc void @pre(ptr addrspace(1)) #0
declare hotspotcc void @post(ptr addrspace(1), ptr addrspace(1)) #0
declare hotspotcc void @unknown(ptr addrspace(1))

; CHECK-LABEL: @disjoint_fields(
; BASE-LABEL: @disjoint_fields(
; CHECK: %before = load atomic i32, ptr addrspace(1) %count unordered
; CHECK: call hotspotcc void @pre
; CHECK: store atomic ptr addrspace(1) %value, ptr addrspace(1) %slot unordered
; CHECK: call hotspotcc void @post
; CHECK-NOT: load atomic i32
; CHECK: %sum = add i32 %before, %before
; BASE: %before = load atomic i32
; BASE: %after = load atomic i32
; BASE: %sum = add i32 %before, %after
define hotspotcc i32 @disjoint_fields(ptr addrspace(1) "java-klass"="1" %holder, ptr addrspace(1) %value) #1 {
  %count = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  %slot = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %before = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @pre(ptr addrspace(1) %slot)
  store atomic ptr addrspace(1) %value, ptr addrspace(1) %slot unordered, align 8
  call hotspotcc void @post(ptr addrspace(1) %slot, ptr addrspace(1) %value)
  %after = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @partial_overlap(
; CHECK: %before = load atomic i32
; CHECK: store atomic i16
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @partial_overlap(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %count = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  %part = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 14
  %before = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @pre(ptr addrspace(1) %count)
  store atomic i16 1, ptr addrspace(1) %part unordered, align 2
  call hotspotcc void @post(ptr addrspace(1) %count, ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @ordered_atomic(
; CHECK: %before = load atomic i32
; CHECK: atomicrmw xchg {{.*}} seq_cst
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @ordered_atomic(ptr addrspace(1) "java-klass"="1" %holder, ptr addrspace(1) %value) #1 {
  %count = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  %slot = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %before = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %old = atomicrmw xchg ptr addrspace(1) %slot, ptr addrspace(1) %value seq_cst, align 8
  call hotspotcc void @post(ptr addrspace(1) %slot, ptr addrspace(1) %value)
  %after = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @fence(
; CHECK: %before = load atomic i32
; CHECK: fence seq_cst
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @fence(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @pre(ptr addrspace(1) %holder)
  fence seq_cst
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; CHECK-LABEL: @unknown_call(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @unknown
; CHECK: %after = load atomic i32
; CHECK: %sum = add i32 %before, %after
define hotspotcc i32 @unknown_call(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %before = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  call hotspotcc void @pre(ptr addrspace(1) %holder)
  call hotspotcc void @unknown(ptr addrspace(1) %holder)
  %after = load atomic i32, ptr addrspace(1) %holder unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; Header and reference locations use the same no-write guarantee.
; CHECK-LABEL: @header_load(
; CHECK: %before = load atomic i64
; CHECK: call hotspotcc void @pre
; CHECK-NOT: load atomic i64
; CHECK: %sum = add i64 %before, %before
define hotspotcc i64 @header_load(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %before = load atomic i64, ptr addrspace(1) %holder unordered, align 8
  call hotspotcc void @pre(ptr addrspace(1) %holder)
  %after = load atomic i64, ptr addrspace(1) %holder unordered, align 8
  %sum = add i64 %before, %after
  ret i64 %sum
}

; CHECK-LABEL: @reference_load(
; CHECK: %before = load atomic ptr addrspace(1)
; CHECK: call hotspotcc void @post
; CHECK-NOT: load atomic ptr addrspace(1)
; CHECK: %sum = add i64 %first, %first
define hotspotcc i64 @reference_load(ptr addrspace(1) "java-klass"="1" %holder, ptr addrspace(1) %value) #1 {
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %before = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8
  call hotspotcc void @post(ptr addrspace(1) %field, ptr addrspace(1) %value)
  %after = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8
  %first = ptrtoint ptr addrspace(1) %before to i64
  %second = ptrtoint ptr addrspace(1) %after to i64
  %sum = add i64 %first, %second
  ret i64 %sum
}

; CHECK-LABEL: @narrow_reference_load(
; CHECK: %before = load atomic ptr addrspace(3)
; CHECK: call hotspotcc void @post
; CHECK-NOT: load atomic ptr addrspace(3)
; CHECK: %sum = add i64 %first, %first
define hotspotcc i64 @narrow_reference_load(ptr addrspace(1) "java-klass"="1" %holder, ptr addrspace(1) %value) #1 {
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  %before = load atomic ptr addrspace(3), ptr addrspace(1) %field unordered, align 4
  call hotspotcc void @post(ptr addrspace(1) %field, ptr addrspace(1) %value)
  %after = load atomic ptr addrspace(3), ptr addrspace(1) %field unordered, align 4
  %first = ptrtoint ptr addrspace(3) %before to i64
  %second = ptrtoint ptr addrspace(3) %after to i64
  %sum = add i64 %first, %second
  ret i64 %sum
}

; The same guarantee covers the fields of a reference that was read from a
; proven location, decoded from a narrow reference or frozen by unswitching.
; A reference read from a proven location.
; CHECK-LABEL: @loaded_root(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @pre
; CHECK-NOT: load atomic i32
; CHECK: %sum = add i32 %before, %before
define hotspotcc i32 @loaded_root(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %object = load atomic ptr addrspace(1), ptr addrspace(1) %link unordered, align 8
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %before = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @pre(ptr addrspace(1) %count)
  %after = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; A reference decoded from a narrow one.
; CHECK-LABEL: @decoded_root(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @pre
; CHECK-NOT: load atomic i32
; CHECK: %sum = add i32 %before, %before
define hotspotcc i32 @decoded_root(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %link unordered, align 4
  %object = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %before = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @pre(ptr addrspace(1) %count)
  %after = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; A reference frozen by unswitching.
; CHECK-LABEL: @frozen_root(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @pre
; CHECK-NOT: load atomic i32
; CHECK: %sum = add i32 %before, %before
define hotspotcc i32 @frozen_root(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %loaded = load atomic ptr addrspace(1), ptr addrspace(1) %link unordered, align 8
  %object = freeze ptr addrspace(1) %loaded
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %before = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @pre(ptr addrspace(1) %count)
  %after = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}

; A narrow reference frozen by unswitching before it is decoded.
; CHECK-LABEL: @frozen_narrow_root(
; CHECK: %before = load atomic i32
; CHECK: call hotspotcc void @pre
; CHECK-NOT: load atomic i32
; CHECK: %sum = add i32 %before, %before
define hotspotcc i32 @frozen_narrow_root(ptr addrspace(1) "java-klass"="1" %holder) #1 {
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %link unordered, align 4
  %frozen = freeze ptr addrspace(3) %narrow
  %object = addrspacecast ptr addrspace(3) %frozen to ptr addrspace(1)
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %before = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @pre(ptr addrspace(1) %count)
  %after = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %sum = add i32 %before, %after
  ret i32 %sum
}


attributes #0 = { nounwind "gc-leaf-function" "jeandle-java-heap-write"="none" }
attributes #1 = { "java-method"="1" }
