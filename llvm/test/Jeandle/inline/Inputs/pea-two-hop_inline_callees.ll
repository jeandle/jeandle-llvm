@jeandle.personality = global ptr null

declare hotspotcc i32 @Op_apply(ptr addrspace(1)) #1 gc "hotspotgc"
declare hotspotcc i32 @Op2_apply(ptr addrspace(1)) #2 gc "hotspotgc"
declare i32 @llvm.experimental.deoptimize.i32(...)

; Inline scope 0. Inlinee-frame deopt layout: method marker, method,
; should-reexecute, duplicated bci, local 0 (this), stack 0 (the receiver).
define available_externally hotspotcc i32 @Holder_run(ptr addrspace(1) %this) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %f = getelementptr inbounds nuw i8, ptr addrspace(1) %this, i64 12
  %inner = load atomic ptr addrspace(1), ptr addrspace(1) %f unordered, align 8, !java-klass !0
  %r = invoke hotspotcc i32 @Op_apply(ptr addrspace(1) %inner) #3 [ "deopt"(i64 393233, i64 101, i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %this, i64 65548, ptr addrspace(1) %inner) ]
      to label %normal unwind label %unwind

normal:
  ret i32 %r

unwind:
  %lp = landingpad i32
          cleanup
  ret i32 -1
}

; Inline scope 1: the CHA target of Op.apply, itself with a virtual call.
define available_externally hotspotcc i32 @Inner_apply(ptr addrspace(1) %this) #4 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %f = getelementptr inbounds nuw i8, ptr addrspace(1) %this, i64 12
  %add = load atomic ptr addrspace(1), ptr addrspace(1) %f unordered, align 8, !java-klass !1
  %r = invoke hotspotcc i32 @Op2_apply(ptr addrspace(1) %add) #5 [ "deopt"(i64 393233, i64 105, i64 0, i32 5, i32 5, i64 12, ptr addrspace(1) %this, i64 65548, ptr addrspace(1) %add) ]
      to label %normal unwind label %unwind

normal:
  ret i32 %r

unwind:
  %lp = landingpad i32
          cleanup
  ret i32 -1
}

; Inline scope 2: the CHA target of Op2.apply.
define available_externally hotspotcc i32 @Add_apply(ptr addrspace(1) %this) #6 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  %d = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) [ "deopt"(i64 393233, i64 103, i64 0, i32 0, i32 0, i64 12, ptr addrspace(1) %this) ]
  ret i32 %d
}

attributes #0 = { "java-method"="101" }
attributes #1 = { "java-method"="102" }
attributes #2 = { "java-method"="106" }
attributes #3 = { "bytecode"="invokeinterface" "call-site"="900" "declared-holder"="550" "statepoint-id"="2" }
attributes #4 = { "java-method"="105" }
attributes #5 = { "bytecode"="invokeinterface" "call-site"="901" "declared-holder"="560" "statepoint-id"="3" }
attributes #6 = { "java-method"="103" }

!java-method-compilation = !{}

!0 = !{i64 550}
!1 = !{i64 560}
