; REQUIRES: asserts
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea-trace -jeandle-dump-pea-ir-function=root -debug-only=cha-devirtualization -jeandle-vm-callback-log=%S/Inputs/pea-before-cha.cblog %s 2>&1 | FileCheck %s
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=converged -jeandle-inline-pea-trace -jeandle-dump-pea-ir-function=root -debug-only=cha-devirtualization -jeandle-vm-callback-log=%S/Inputs/pea-before-cha.cblog %s 2>&1 | FileCheck %s

; One receiver is already exact while another is hidden behind a fresh
; holder's field. PEA must forward the latter before CHA resolves either
; call, so progress at the exact call cannot defer the field feedback until
; after profile specialization. Keep both targets uninlined to inspect them.
; Klass 500 represents a final concrete receiver class.

@jeandle.personality = global ptr null

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc i1 @jeandle.check_instanceof(ptr, ptr addrspace(1))
declare hotspotcc ptr @jeandle.load_klass(ptr addrspace(1)) #4
declare hotspotcc i1 @jeandle.check_exact_klass(ptr, ptr) #4
declare hotspotcc i32 @virtual_target(ptr addrspace(1)) #1 gc "hotspotgc"

define hotspotcc i32 @root(ptr addrspace(1) nonnull "java-klass"="500" "java-klass-exact" %receiver) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %holder = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false)
            to label %body unwind label %unwind
body:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 8
  store atomic ptr addrspace(1) %receiver, ptr addrspace(1) %field unordered, align 8
  %first = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %receiver) #2 [ "deopt"(i64 0, i32 6, i32 6) ]
           to label %second.call unwind label %unwind
second.call:
  %loaded = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8
  %second = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %loaded) #3 [ "deopt"(i64 0, i32 7, i32 7) ]
            to label %normal unwind label %unwind
normal:
  %sum = add i32 %first, %second
  ret i32 %sum
unwind:
  %exception = landingpad i64 cleanup
  ret i32 -1
}

attributes #0 = { "java-method"="100" }
attributes #1 = { "java-method"="200" }
attributes #2 = { "bytecode"="invokevirtual" "declared-holder"="300" "statepoint-id"="43" "statepoint-num-patch-bytes"="15" }
attributes #3 = { "bytecode"="invokevirtual" "declared-holder"="300" "statepoint-id"="42" "statepoint-num-patch-bytes"="15" }
attributes #4 = { noinline "lower-phase"="1" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!0 = !{i32 5}

; CHECK: INLINE-PEA begin function=root iteration=0
; CHECK: PEA-DUMP before iter=0 function root
; CHECK: %first = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %receiver)
; CHECK: %loaded = load atomic ptr addrspace(1)
; CHECK: %second = invoke hotspotcc i32 @virtual_target(ptr addrspace(1) %loaded)
; CHECK: PEA-DUMP after iter=0 function root
; CHECK: %first = invoke hotspotcc i32 @virtual_target(ptr addrspace(1){{( (nonnull|noundef))*}} %receiver)
; CHECK: %second = invoke hotspotcc i32 @virtual_target(ptr addrspace(1){{( (nonnull|noundef))*}} %receiver)
; CHECK: INLINE-PEA end function=root iteration=0 changed=1
; CHECK-COUNT-2: CHA: devirtualized {{.*}}@resolved_target(
; CHECK: ; ModuleID =
; CHECK: define hotspotcc i32 @root(
; CHECK-NOT: %holder =
; CHECK-NOT: %loaded =
; CHECK: %first = invoke hotspotcc i32 @resolved_target(ptr addrspace(1){{( (nonnull|noundef))*}} %receiver)
; CHECK: %second = invoke hotspotcc i32 @resolved_target(ptr addrspace(1){{( (nonnull|noundef))*}} %receiver)
; CHECK: %common.ret.op = phi i32 [ %sum, %normal ], [ -1, %unwind ]
; CHECK-NEXT: ret i32 %common.ret.op
; CHECK: %sum = add i32 %first, %second
; CHECK-NEXT: br label %common.ret
