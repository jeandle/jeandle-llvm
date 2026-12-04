; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=off -jeandle-vm-callback-log=%S/Inputs/pea-monomorphic-method-handle.cblog %s 2>&1 | FileCheck %s --check-prefix=OFF
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=converged -jeandle-inline-pea-trace -jeandle-pea-iterations=1 -jeandle-dump-pea-ir=root -jeandle-vm-callback-log=%S/Inputs/pea-monomorphic-method-handle.cblog %s 2>&1 | FileCheck %s --check-prefixes=PEA,CHECK
; RUN: opt -S -passes=jeandle-inline-driver -verify-each -jeandle-inline-pea=converged -jeandle-inline-pea-budget=0 -jeandle-inline-pea-trace -jeandle-vm-callback-log=%S/Inputs/pea-monomorphic-method-handle.cblog %s 2>&1 | FileCheck %s --check-prefix=OFF --implicit-check-not='INLINE-PEA begin'
;
; The invokeBasic call already has monomorphic-target, but its MethodHandle
; receiver is loaded from a local holder. Early PEA must still run: forwarding
; the stored constant handle enables CHA to rebuild the invoke with its actual
; target and signature. The VM declines both inline requests so the direct
; target remains observable independently of inline policy.

@jeandle.personality = global ptr null
@oop_handle_java.lang.invoke.MethodHandle_5 = external dso_local global ptr addrspace(1)

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare hotspotcc ptr addrspace(1) @"java_lang_invoke_MethodHandle_invokeBasic(Ljava/lang/Object;)Ljava/lang/Object;"(ptr addrspace(1), ptr addrspace(1)) #1 gc "hotspotgc"

define hotspotcc ptr addrspace(1) @root(ptr addrspace(1) %arg) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %method_handle = load ptr addrspace(1), ptr @oop_handle_java.lang.invoke.MethodHandle_5, align 8
  %holder = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr inttoptr (i64 5 to ptr), i32 16, i1 false)
          to label %body unwind label %unwind

body:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 8
  store atomic ptr addrspace(1) %method_handle, ptr addrspace(1) %field unordered, align 8
  %loaded = load atomic ptr addrspace(1), ptr addrspace(1) %field unordered, align 8
  %result = invoke hotspotcc ptr addrspace(1) @"java_lang_invoke_MethodHandle_invokeBasic(Ljava/lang/Object;)Ljava/lang/Object;"(ptr addrspace(1) %loaded, ptr addrspace(1) %arg) #2 [ "deopt"(i64 0, i32 17, i32 17, i64 12, ptr addrspace(1) %arg, i64 65548, ptr addrspace(1) %loaded) ]
          to label %normal unwind label %unwind

normal:
  ret ptr addrspace(1) %result

unwind:
  %exception = landingpad i64 cleanup
  ret ptr addrspace(1) null
}

attributes #0 = { "java-method"="100" }
attributes #1 = { "java-method"="200" }
attributes #2 = { "bytecode"="invokehandle" "monomorphic-target" "declared-holder"="300" "mh-intrinsic-name"="_invokeBasic" "statepoint-id"="18" "statepoint-num-patch-bytes"="5" }

!java-method-compilation = !{}
!static-call-patch-size = !{!0}
!dynamic-call-patch-size = !{!1}
!0 = !{i32 5}
!1 = !{i32 15}

; OFF-LABEL: define hotspotcc ptr addrspace(1) @root(
; OFF: %holder = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; OFF: store atomic ptr addrspace(1) %method_handle
; OFF: %loaded = load atomic ptr addrspace(1)
; OFF: invoke hotspotcc ptr addrspace(1) @"java_lang_invoke_MethodHandle_invokeBasic(Ljava/lang/Object;)Ljava/lang/Object;"(ptr addrspace(1) %loaded, ptr addrspace(1) %arg)

; PEA: INLINE-PEA begin function=root iteration=0 run=1
; PEA: PEA-DUMP before iter=0 function root
; PEA: %holder = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance
; PEA: store atomic ptr addrspace(1) %method_handle
; PEA: %loaded = load atomic ptr addrspace(1)
; PEA: invoke hotspotcc ptr addrspace(1) @"java_lang_invoke_MethodHandle_invokeBasic(Ljava/lang/Object;)Ljava/lang/Object;"(ptr addrspace(1) %loaded, ptr addrspace(1) %arg)
; PEA: PEA-DUMP after iter=0 function root transform_idle=0
; PEA-NOT: @jeandle.new_instance
; PEA-NOT: store atomic
; PEA-NOT: load atomic
; PEA: invoke hotspotcc ptr addrspace(1) @"java_lang_invoke_MethodHandle_invokeBasic(Ljava/lang/Object;)Ljava/lang/Object;"(ptr addrspace(1) %method_handle, ptr addrspace(1) %arg)
; PEA: PEA-SUMMARY function root rounds=1 stop=iteration-cap
; PEA: INLINE-PEA end function=root iteration=0 changed=1

; CHECK: define hotspotcc ptr addrspace(1) @root(
; CHECK-NOT: @jeandle.new_instance
; CHECK-NOT: load atomic
; CHECK-NOT: @"java_lang_invoke_MethodHandle_invokeBasic
; CHECK: invoke hotspotcc ptr addrspace(1) @"Target_invoke(Ljava/lang/invoke/MethodHandle;Ljava/lang/Object;)Ljava/lang/Object;"(ptr addrspace(1) %method_handle, ptr addrspace(1) %arg) #[[CALLATTR:[0-9]+]]
; CHECK-SAME: [ "deopt"(i64 0, i32 17, i32 17, i64 12, ptr addrspace(1) %arg, i64 65548, ptr addrspace(1) %method_handle) ]
; CHECK: declare hotspotcc ptr addrspace(1) @"Target_invoke(Ljava/lang/invoke/MethodHandle;Ljava/lang/Object;)Ljava/lang/Object;"(ptr addrspace(1), ptr addrspace(1)) #[[TARGETATTR:[0-9]+]] gc "hotspotgc"
; CHECK: attributes #[[TARGETATTR]] = { "java-method"="500" }
; CHECK: attributes #[[CALLATTR]] = { "bytecode"="invokestatic" {{.*}}"monomorphic-target"{{.*}}"statepoint-num-patch-bytes"="5"{{.*}} }
