; RUN: opt -S -verify-each -passes=recover-type-info -jeandle-vm-callback-log=%S/Inputs/recover-atomic-witness.cblog %s -o %t.once
; RUN: FileCheck %s < %t.once
; RUN: opt -S -verify-each -passes='recover-type-info,recover-type-info' -jeandle-vm-callback-log=%S/Inputs/recover-atomic-witness.cblog %s -o %t.twice
; RUN: diff -u %t.once %t.twice

; Atomic witnesses derive their type from the accessed field or array element.
; Expected and replacement operands may have unrelated types.
target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

declare ptr addrspace(1) @opaque()
declare i1 @jeandle.check_instanceof(ptr, ptr addrspace(1) nonnull)

define void @xchg_field_p1(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(1) "java-klass"="99" %expected, ptr addrspace(1) "java-klass"="99" %new, i64 %idx) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  ret void
}
; CHECK-LABEL: @xchg_field_p1(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass ![[FIELD:[0-9]+]]

define void @xchg_array_const_p1(ptr addrspace(1) "java-klass"="20" %base, ptr addrspace(1) "java-klass"="99" %expected, ptr addrspace(1) "java-klass"="99" %new, i64 %idx) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  ret void
}
; CHECK-LABEL: @xchg_array_const_p1(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass-exact ![[EXACT:[0-9]+]], !java-klass ![[ELEM:[0-9]+]]

define void @xchg_array_variable_p1(ptr addrspace(1) "java-klass"="20" %base, ptr addrspace(1) "java-klass"="99" %expected, ptr addrspace(1) "java-klass"="99" %new, i64 %idx) #0 {
  %header = getelementptr i8, ptr addrspace(1) %base, i64 16
  %addr = getelementptr ptr addrspace(1), ptr addrspace(1) %header, i64 %idx
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  ret void
}
; CHECK-LABEL: @xchg_array_variable_p1(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass-exact ![[EXACT:[0-9]+]], !java-klass ![[ELEM:[0-9]+]]

define void @xchg_field_p3(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(3) "java-klass"="99" %expected, ptr addrspace(3) "java-klass"="99" %new, i64 %idx) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(3) %new seq_cst
  ret void
}
; CHECK-LABEL: @xchg_field_p3(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass ![[FIELD:[0-9]+]]

define void @xchg_array_const_p3(ptr addrspace(1) "java-klass"="20" %base, ptr addrspace(3) "java-klass"="99" %expected, ptr addrspace(3) "java-klass"="99" %new, i64 %idx) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(3) %new seq_cst
  ret void
}
; CHECK-LABEL: @xchg_array_const_p3(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass-exact ![[EXACT:[0-9]+]], !java-klass ![[ELEM:[0-9]+]]

define void @xchg_array_variable_p3(ptr addrspace(1) "java-klass"="20" %base, ptr addrspace(3) "java-klass"="99" %expected, ptr addrspace(3) "java-klass"="99" %new, i64 %idx) #0 {
  %header = getelementptr i8, ptr addrspace(1) %base, i64 16
  %addr = getelementptr ptr addrspace(3), ptr addrspace(1) %header, i64 %idx
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(3) %new seq_cst
  ret void
}
; CHECK-LABEL: @xchg_array_variable_p3(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass-exact ![[EXACT:[0-9]+]], !java-klass ![[ELEM:[0-9]+]]

define void @cmpxchg_field_p1(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(1) "java-klass"="99" %expected, ptr addrspace(1) "java-klass"="99" %new, i64 %idx) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %pair = cmpxchg weak ptr addrspace(1) %addr, ptr addrspace(1) %expected, ptr addrspace(1) %new acq_rel acquire
  %w = extractvalue { ptr addrspace(1), i1 } %pair, 0
  %success = extractvalue { ptr addrspace(1), i1 } %pair, 1
  ret void
}
; CHECK-LABEL: @cmpxchg_field_p1(
; CHECK: %w = extractvalue {{.*}} %pair, 0, !java-klass ![[FIELD:[0-9]+]]

define void @cmpxchg_array_const_p1(ptr addrspace(1) "java-klass"="20" %base, ptr addrspace(1) "java-klass"="99" %expected, ptr addrspace(1) "java-klass"="99" %new, i64 %idx) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %pair = cmpxchg weak ptr addrspace(1) %addr, ptr addrspace(1) %expected, ptr addrspace(1) %new acq_rel acquire
  %w = extractvalue { ptr addrspace(1), i1 } %pair, 0
  %success = extractvalue { ptr addrspace(1), i1 } %pair, 1
  ret void
}
; CHECK-LABEL: @cmpxchg_array_const_p1(
; CHECK: %w = extractvalue {{.*}} %pair, 0, !java-klass-exact ![[EXACT:[0-9]+]], !java-klass ![[ELEM:[0-9]+]]

define void @cmpxchg_array_variable_p1(ptr addrspace(1) "java-klass"="20" %base, ptr addrspace(1) "java-klass"="99" %expected, ptr addrspace(1) "java-klass"="99" %new, i64 %idx) #0 {
  %header = getelementptr i8, ptr addrspace(1) %base, i64 16
  %addr = getelementptr ptr addrspace(1), ptr addrspace(1) %header, i64 %idx
  %pair = cmpxchg weak ptr addrspace(1) %addr, ptr addrspace(1) %expected, ptr addrspace(1) %new acq_rel acquire
  %w = extractvalue { ptr addrspace(1), i1 } %pair, 0
  %success = extractvalue { ptr addrspace(1), i1 } %pair, 1
  ret void
}
; CHECK-LABEL: @cmpxchg_array_variable_p1(
; CHECK: %w = extractvalue {{.*}} %pair, 0, !java-klass-exact ![[EXACT:[0-9]+]], !java-klass ![[ELEM:[0-9]+]]

define void @cmpxchg_field_p3(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(3) "java-klass"="99" %expected, ptr addrspace(3) "java-klass"="99" %new, i64 %idx) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %pair = cmpxchg weak ptr addrspace(1) %addr, ptr addrspace(3) %expected, ptr addrspace(3) %new acq_rel acquire
  %w = extractvalue { ptr addrspace(3), i1 } %pair, 0
  %success = extractvalue { ptr addrspace(3), i1 } %pair, 1
  ret void
}
; CHECK-LABEL: @cmpxchg_field_p3(
; CHECK: %w = extractvalue {{.*}} %pair, 0, !java-klass ![[FIELD:[0-9]+]]

define void @cmpxchg_array_const_p3(ptr addrspace(1) "java-klass"="20" %base, ptr addrspace(3) "java-klass"="99" %expected, ptr addrspace(3) "java-klass"="99" %new, i64 %idx) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %pair = cmpxchg weak ptr addrspace(1) %addr, ptr addrspace(3) %expected, ptr addrspace(3) %new acq_rel acquire
  %w = extractvalue { ptr addrspace(3), i1 } %pair, 0
  %success = extractvalue { ptr addrspace(3), i1 } %pair, 1
  ret void
}
; CHECK-LABEL: @cmpxchg_array_const_p3(
; CHECK: %w = extractvalue {{.*}} %pair, 0, !java-klass-exact ![[EXACT:[0-9]+]], !java-klass ![[ELEM:[0-9]+]]

define void @cmpxchg_array_variable_p3(ptr addrspace(1) "java-klass"="20" %base, ptr addrspace(3) "java-klass"="99" %expected, ptr addrspace(3) "java-klass"="99" %new, i64 %idx) #0 {
  %header = getelementptr i8, ptr addrspace(1) %base, i64 16
  %addr = getelementptr ptr addrspace(3), ptr addrspace(1) %header, i64 %idx
  %pair = cmpxchg weak ptr addrspace(1) %addr, ptr addrspace(3) %expected, ptr addrspace(3) %new acq_rel acquire
  %w = extractvalue { ptr addrspace(3), i1 } %pair, 0
  %success = extractvalue { ptr addrspace(3), i1 } %pair, 1
  ret void
}
; CHECK-LABEL: @cmpxchg_array_variable_p3(
; CHECK: %w = extractvalue {{.*}} %pair, 0, !java-klass-exact ![[EXACT:[0-9]+]], !java-klass ![[ELEM:[0-9]+]]

define void @cast_and_chain(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(3) %new) #0 {
  %raw = addrspacecast ptr addrspace(1) %base to ptr
  %addr = getelementptr i8, ptr %raw, i64 16
  %w = atomicrmw xchg ptr %addr, ptr addrspace(3) %new monotonic
  %decoded = addrspacecast ptr addrspace(3) %w to ptr addrspace(1)
  %next.addr = getelementptr i8, ptr addrspace(1) %decoded, i64 20
  %pair = cmpxchg ptr addrspace(1) %next.addr, ptr addrspace(1) null, ptr addrspace(1) null seq_cst seq_cst
  %next = extractvalue { ptr addrspace(1), i1 } %pair, 0
  %leaf.addr = getelementptr i8, ptr addrspace(1) %next, i64 24
  %leaf = load ptr addrspace(1), ptr addrspace(1) %leaf.addr
  ret void
}
; CHECK-LABEL: @cast_and_chain(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass ![[FIELD]]
; CHECK: %next = extractvalue {{.*}}, 0, !java-klass-exact ![[EXACT]], !java-klass ![[ELEM]]
; CHECK: %leaf = load {{.*}}, !java-klass ![[LEAF:[0-9]+]]

define void @loop_witness(ptr addrspace(1) "java-klass"="5" %base, i1 %again) #0 {
entry:
  br label %loop
loop:
  %p = phi ptr addrspace(1) [ %base, %entry ], [ %w, %loop ]
  %addr = getelementptr i8, ptr addrspace(1) %p, i64 32
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) null seq_cst
  br i1 %again, label %loop, label %exit
exit:
  ret void
}
; CHECK-LABEL: @loop_witness(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass ![[BASE:[0-9]+]]

define void @xchg_context() #0 {
entry:
  %base = call ptr addrspace(1) @opaque()
  %check = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 5 to ptr), ptr addrspace(1) nonnull %base)
  br i1 %check, label %pass, label %fail
pass:
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) null acquire
  br label %fail
fail:
  ret void
}
; CHECK-LABEL: @xchg_context(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass ![[FIELD]]

define void @cmpxchg_context() #0 {
entry:
  %base = call ptr addrspace(1) @opaque()
  %check = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 5 to ptr), ptr addrspace(1) nonnull %base)
  br i1 %check, label %pass, label %fail
pass:
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) null, ptr addrspace(1) null acquire acquire
  %w = extractvalue { ptr addrspace(1), i1 } %pair, 0
  br label %fail
fail:
  ret void
}
; CHECK-LABEL: @cmpxchg_context(
; CHECK: %w = extractvalue {{.*}}, 0, !java-klass ![[FIELD]]

define void @unknown_base(ptr addrspace(1) %base, ptr addrspace(1) "java-klass"="99" %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) %new, ptr addrspace(1) %new seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @unknown_base(
; CHECK: %w = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0{{$}}

define void @variable_field(ptr addrspace(1) "java-klass"="5" %base, i64 %idx, ptr addrspace(1) "java-klass"="99" %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 %idx
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) %new, ptr addrspace(1) %new seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @variable_field(
; CHECK: %w = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0{{$}}

define void @missing_field(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(1) "java-klass"="99" %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 40
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) %new, ptr addrspace(1) %new seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @missing_field(
; CHECK: %w = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0{{$}}

define void @interface_field(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(1) "java-klass"="99" %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 48
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) %new, ptr addrspace(1) %new seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @interface_field(
; CHECK: %w = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0{{$}}

define void @interface_array(ptr addrspace(1) "java-klass"="21" %base, ptr addrspace(1) "java-klass"="99" %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) %new, ptr addrspace(1) %new seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @interface_array(
; CHECK: %w = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0{{$}}

define void @huge_offset(ptr addrspace(1) "java-klass"="5" %base, ptr addrspace(1) "java-klass"="99" %new) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 4294967312
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) %new seq_cst
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) %new, ptr addrspace(1) %new seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @huge_offset(
; CHECK: %w = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0{{$}}

define void @native_base(ptr %base, ptr addrspace(1) "java-klass"="99" %new) #0 {
  %addr = getelementptr i8, ptr %base, i64 16
  %w = atomicrmw xchg ptr %addr, ptr addrspace(1) %new seq_cst
  %pair = cmpxchg ptr %addr, ptr addrspace(1) %new, ptr addrspace(1) %new seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @native_base(
; CHECK: %w = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0{{$}}

define void @stack_base(ptr addrspace(1) "java-klass"="99" %new) #0 {
  %addr = alloca ptr addrspace(1)
  %w = atomicrmw xchg ptr %addr, ptr addrspace(1) %new seq_cst
  %pair = cmpxchg ptr %addr, ptr addrspace(1) %new, ptr addrspace(1) %new seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @stack_base(
; CHECK: %w = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0{{$}}

define void @unrelated_extract(ptr addrspace(1) "java-klass"="99" %new) #0 {
  %pair = insertvalue { ptr addrspace(1), i1 } poison, ptr addrspace(1) %new, 0
  %w = extractvalue { ptr addrspace(1), i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @unrelated_extract(
; CHECK: %w = extractvalue {{.*}} %pair, 0{{$}}

define void @integer_and_native_results(ptr addrspace(1) "java-klass"="5" %base) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %integer = atomicrmw xchg ptr addrspace(1) %addr, i64 0 seq_cst
  %native = atomicrmw xchg ptr addrspace(1) %addr, ptr null seq_cst
  %pair = cmpxchg ptr addrspace(1) %addr, ptr null, ptr null seq_cst seq_cst
  %w = extractvalue { ptr, i1 } %pair, 0
  ret void
}
; CHECK-LABEL: @integer_and_native_results(
; CHECK: %integer = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %native = atomicrmw xchg {{.*}}seq_cst, align {{[0-9]+}}{{$}}
; CHECK: %w = extractvalue {{.*}} %pair, 0{{$}}

; A check after the cmpxchg cannot supply a fact at the memory access.
define void @late_context() #0 {
entry:
  %base = call ptr addrspace(1) @opaque()
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) null, ptr addrspace(1) null seq_cst seq_cst
  %check = call i1 @jeandle.check_instanceof(ptr inttoptr (i64 5 to ptr), ptr addrspace(1) nonnull %base)
  br i1 %check, label %pass, label %fail
pass:
  %w = extractvalue { ptr addrspace(1), i1 } %pair, 0
  br label %fail
fail:
  ret void
}
; CHECK-LABEL: @late_context(
; CHECK: %pair = cmpxchg
; CHECK: %w = extractvalue {{.*}} %pair, 0{{$}}

define void @stale_exact(ptr addrspace(1) "java-klass"="5" %base) #0 {
  %addr = getelementptr i8, ptr addrspace(1) %base, i64 16
  %w = atomicrmw xchg ptr addrspace(1) %addr, ptr addrspace(1) null seq_cst, !java-klass-exact !0
  %pair = cmpxchg ptr addrspace(1) %addr, ptr addrspace(1) null, ptr addrspace(1) null seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0, !java-klass-exact !0
  ret void
}
; CHECK-LABEL: @stale_exact(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass ![[FIELD]]{{$}}
; CHECK: %c = extractvalue {{.*}} %pair, 0, !java-klass ![[FIELD]]{{$}}

define void @preserve_metadata(ptr addrspace(1) %unknown) #0 {
  %w = atomicrmw xchg ptr addrspace(1) %unknown, ptr addrspace(1) null seq_cst, !java-klass !1, !java-klass-exact !0
  %pair = cmpxchg ptr addrspace(1) %unknown, ptr addrspace(1) null, ptr addrspace(1) null seq_cst seq_cst
  %c = extractvalue { ptr addrspace(1), i1 } %pair, 0, !java-klass !1, !java-klass-exact !0
  %addr = getelementptr i8, ptr addrspace(1) %c, i64 20
  %leaf = load ptr addrspace(1), ptr addrspace(1) %addr
  ret void
}
; CHECK-LABEL: @preserve_metadata(
; CHECK: %w = atomicrmw xchg {{.*}}, !java-klass-exact ![[EXACT]], !java-klass ![[FIELD]]
; CHECK: %c = extractvalue {{.*}} %pair, 0, !java-klass-exact ![[EXACT]], !java-klass ![[FIELD]]
; CHECK: %leaf = load {{.*}}, !java-klass-exact ![[EXACT]], !java-klass ![[ELEM]]

attributes #0 = { "java-method"="0" }
!java-method-compilation = !{}
!0 = !{}
!1 = !{i64 7}
; CHECK-DAG: ![[FIELD]] = !{i64 7}
; CHECK-DAG: ![[ELEM]] = !{i64 9}
; CHECK-DAG: ![[EXACT]] = !{}
; CHECK-DAG: ![[LEAF]] = !{i64 11}
; CHECK-DAG: ![[BASE]] = !{i64 5}
