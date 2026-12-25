; RUN: opt -S -passes="require<partial-escape-analysis>,partial-escape-transform" %s | FileCheck %s

; A deopt-pool rewrite rebuilds the safepoint call around the rewritten
; "deopt" bundle. The rebuilt call is the same safepoint, so the instruction
; metadata attached to the original must travel with it. The only Jeandle
; instruction metadata that lives on safepoint calls is inline-scope-id (the
; inline driver reads it from Java invokes that survive PEA); java-klass and
; java-klass-exact live on loads and the null/range checks on branches.

declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
declare i32 @__gxx_personality_v0(...)

define i32 @deopt_pool_rewrite_keeps_metadata(i32 %a) gc "hotspotgc" personality ptr @__gxx_personality_v0 {
entry:
  %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
            ptr inttoptr (i64 12345 to ptr), i32 24, i1 false)
       to label %n unwind label %u
n:
  %s1 = getelementptr inbounds i8, ptr addrspace(1) %o, i64 16
  store atomic i32 %a, ptr addrspace(1) %s1 unordered, align 4
  ; Deoptimize with the live VO in the bundle: one locals entry
  ; (enc LocalType index=0 T_OBJECT = 12, %o) after the duplicated-BCI marker.
  %r = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10)
       [ "deopt"(i32 99, i32 99, i64 12, ptr addrspace(1) %o) ], !inline-scope-id !{i32 5}
  ret i32 %r
u:
  %lp = landingpad i64 cleanup
  resume i64 %lp
}

declare i32 @llvm.experimental.deoptimize.i32(...)

; The VO is described (ScalarValueType header 262156 = (0<<32)|(4<<16)|12)
; and eliminated, and the rewritten deoptimize call still carries its
; inline-scope-id metadata.
; CHECK-LABEL: define i32 @deopt_pool_rewrite_keeps_metadata
; CHECK-NOT: jeandle.new_instance
; CHECK: call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10){{.*}}262156
; CHECK-SAME: !inline-scope-id ![[SCOPE:[0-9]+]]
; CHECK: ![[SCOPE]] = !{i32 5}

!java-method-compilation = !{}
