@jeandle.personality = global ptr null

declare hotspotcc i32 @Op_apply(ptr addrspace(1)) #1 gc "hotspotgc"
declare i32 @llvm.experimental.deoptimize.i32(...)

; Inlinee-frame deopt layout: method marker, method, should-reexecute,
; duplicated bci, then local 0 (this) and stack 0 (the receiver). The driver
; prepends the caller's root scope when inlining.
define available_externally hotspotcc i32 @Holder_run(ptr addrspace(1) %this) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %f = getelementptr inbounds nuw i8, ptr addrspace(1) %this, i64 12
  %op = load atomic ptr addrspace(1), ptr addrspace(1) %f unordered, align 8, !java-klass !0
  ; Deliberately without monomorphic-target: only CHA after PEA can resolve it.
  %r = invoke hotspotcc i32 @Op_apply(ptr addrspace(1) %op) #2 [ "deopt"(i64 393233, i64 101, i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %this, i64 65548, ptr addrspace(1) %op) ]
      to label %normal unwind label %unwind

normal:
  ret i32 %r

unwind:
  %lp = landingpad i32
          cleanup
  ret i32 -1
}

; A deopt-bearing body: the deopt call's bundle is merged onto the
; PEA-rewritten caller bundle when this is inlined.
define available_externally hotspotcc i32 @Add_apply(ptr addrspace(1) %this) #3 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) [ "deopt"(i64 393233, i64 103, i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %this) ]
  ret i32 %d
}

attributes #0 = { "java-method"="101" }
attributes #1 = { "java-method"="102" }
attributes #2 = { "bytecode"="invokeinterface" "call-site"="900" "declared-holder"="550" "statepoint-id"="2" }
attributes #3 = { "java-method"="103" }

!java-method-compilation = !{}

!0 = !{i64 550}
