; RUN: opt -S -verify-each -passes=jeandle-inline-driver -jeandle-inline-pea-trace -jeandle-dump-pea-ir-function=root -jeandle-vm-callback-log=%S/Inputs/pea-nested-feedback.cblog %s 2>&1 | FileCheck %s --check-prefix=DEFAULT --implicit-check-not='run=3'
; RUN: opt -S -verify-each -passes=jeandle-inline-driver -jeandle-inline-pea-budget=1 -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-nested-feedback.cblog %s 2>&1 | FileCheck %s --check-prefix=LIMIT --implicit-check-not='run=2'
; RUN: opt -S -verify-each -passes=jeandle-inline-driver -jeandle-pea-iterations=1 -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-nested-feedback.cblog %s 2>&1 | FileCheck %s --check-prefix=SINGLE --implicit-check-not='run=4'
; RUN: opt -S -verify-each -passes=jeandle-inline-driver -jeandle-inline-pea-budget=0 -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-nested-feedback.cblog %s 2>&1 | FileCheck %s --check-prefix=DISABLED --implicit-check-not='INLINE-PEA begin'
; RUN: opt -S -verify-each -passes=jeandle-inline-driver -jeandle-pea=false -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-nested-feedback.cblog %s 2>&1 | FileCheck %s --check-prefix=DISABLED --implicit-check-not='INLINE-PEA begin'
; RUN: opt -S -verify-each -passes=jeandle-inline-driver -jeandle-pea-iterations=0 -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-nested-feedback.cblog %s 2>&1 | FileCheck %s --check-prefix=DISABLED --implicit-check-not='INLINE-PEA begin'
; RUN: opt -S -verify-each -passes=jeandle-inline-driver -jeandle-inline-pea=off -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-nested-feedback.cblog %s 2>&1 | FileCheck %s --check-prefix=DISABLED --implicit-check-not='INLINE-PEA begin'

; Each merge exposes another holder field in the next PEA round. Three
; nested holders need more than the default two inner rounds to reveal the
; exact receiver. Continue within the driver budget without resetting scopes.
; The allocation invokes retain their original exception and deopt states.

@jeandle.personality = global ptr null
declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare hotspotcc ptr @jeandle.load_klass(ptr addrspace(1)) #3
declare hotspotcc i1 @jeandle.check_exact_klass(ptr, ptr) #3
declare hotspotcc i32 @virtual_target(ptr addrspace(1)) #1 gc "hotspotgc"
define hotspotcc i32 @root(i1 %cond, ptr addrspace(1) nonnull "java-klass"="500" "java-klass-exact" %receiver) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  br i1 %cond, label %left, label %right
left:
  %left0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 1, i32 1, i64 12, ptr addrspace(1) %receiver) ] to label %left_cont0 unwind label %unwind
left_cont0:
  %left1 = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 2, i32 2, i64 12, ptr addrspace(1) %receiver, i64 65548, ptr addrspace(1) %left0) ] to label %left_cont1 unwind label %unwind
left_cont1:
  %left2 = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %receiver, i64 65548, ptr addrspace(1) %left0, i64 4295032844, ptr addrspace(1) %left1) ] to label %left_cont2 unwind label %unwind
left_cont2:
  %left_field0 = getelementptr inbounds i8, ptr addrspace(1) %left0, i64 8
  store atomic ptr addrspace(1) %left1, ptr addrspace(1) %left_field0 unordered, align 8
  %left_field1 = getelementptr inbounds i8, ptr addrspace(1) %left1, i64 8
  store atomic ptr addrspace(1) %left2, ptr addrspace(1) %left_field1 unordered, align 8
  %left_field2 = getelementptr inbounds i8, ptr addrspace(1) %left2, i64 8
  store atomic ptr addrspace(1) %receiver, ptr addrspace(1) %left_field2 unordered, align 8
  br label %merge
right:
  %right0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 1, i32 1, i64 12, ptr addrspace(1) %receiver) ] to label %right_cont0 unwind label %unwind
right_cont0:
  %right1 = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 2, i32 2, i64 12, ptr addrspace(1) %receiver, i64 65548, ptr addrspace(1) %right0) ] to label %right_cont1 unwind label %unwind
right_cont1:
  %right2 = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false) [ "deopt"(i64 0, i32 3, i32 3, i64 12, ptr addrspace(1) %receiver, i64 65548, ptr addrspace(1) %right0, i64 4295032844, ptr addrspace(1) %right1) ] to label %right_cont2 unwind label %unwind
right_cont2:
  %right_field0 = getelementptr inbounds i8, ptr addrspace(1) %right0, i64 8
  store atomic ptr addrspace(1) %right1, ptr addrspace(1) %right_field0 unordered, align 8
  %right_field1 = getelementptr inbounds i8, ptr addrspace(1) %right1, i64 8
  store atomic ptr addrspace(1) %right2, ptr addrspace(1) %right_field1 unordered, align 8
  %right_field2 = getelementptr inbounds i8, ptr addrspace(1) %right2, i64 8
  store atomic ptr addrspace(1) %receiver, ptr addrspace(1) %right_field2 unordered, align 8
  br label %merge
merge:
  %holder = phi ptr addrspace(1) [ %left0, %left_cont2 ], [ %right0, %right_cont2 ]
  %field0 = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 8
  %loaded0 = load atomic ptr addrspace(1), ptr addrspace(1) %field0 unordered, align 8
  %field1 = getelementptr inbounds i8, ptr addrspace(1) %loaded0, i64 8
  %loaded1 = load atomic ptr addrspace(1), ptr addrspace(1) %field1 unordered, align 8
  %field2 = getelementptr inbounds i8, ptr addrspace(1) %loaded1, i64 8
  %loaded2 = load atomic ptr addrspace(1), ptr addrspace(1) %field2 unordered, align 8
  %result = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %loaded2) #2 [ "deopt"(i64 0, i32 7, i32 7) ] to label %normal unwind label %unwind
normal:
  ret i32 %result
unwind:
  %ex = landingpad i64 cleanup
  ret i32 -1
}
attributes #0 = { "java-method"="100" }
attributes #1 = { "java-method"="200" }
attributes #2 = { "bytecode"="invokevirtual" "declared-holder"="300" "statepoint-id"="42" "statepoint-num-patch-bytes"="15" }
attributes #3 = { noinline "lower-phase"="1" }
!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!0 = !{i32 5}

; DEFAULT: INLINE-PEA begin function=root iteration=0 run=1
; DEFAULT: PEA-SUMMARY function root rounds=2 stop=iteration-cap
; DEFAULT: INLINE-PEA begin function=root iteration=1 run=2
; DEFAULT: ; ModuleID =
; DEFAULT: define hotspotcc i32 @root(
; DEFAULT-NEXT: entry:
; DEFAULT-NEXT: ret i32 42

; LIMIT: INLINE-PEA begin function=root iteration=0 run=1
; LIMIT: ; ModuleID =
; LIMIT-LABEL: define hotspotcc i32 @root(
; LIMIT: %result = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %loaded2)
; LIMIT: ret i32

; SINGLE: INLINE-PEA begin function=root iteration=0 run=1
; SINGLE: INLINE-PEA begin function=root iteration=1 run=2
; SINGLE: INLINE-PEA begin function=root iteration=2 run=3
; SINGLE: ; ModuleID =
; SINGLE-LABEL: define hotspotcc i32 @root(
; SINGLE-NEXT: entry:
; SINGLE-NEXT: ret i32 42

; DISABLED-LABEL: define hotspotcc i32 @root(
; DISABLED: %left0 = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; DISABLED: %loaded2 = load atomic ptr addrspace(1)
; DISABLED: %result = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %loaded2)
