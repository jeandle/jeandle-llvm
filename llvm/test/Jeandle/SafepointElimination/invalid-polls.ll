; REQUIRES: asserts
; RUN: split-file %s %t
; RUN: opt -disable-output -passes='java-operation-lower<phase=0>' %t/address.ll
; RUN: not --crash opt -disable-output -passes='java-operation-lower<phase=0>' %t/invoke.ll 2>&1 | FileCheck %s --check-prefix=INVOKE
; RUN: not --crash opt -disable-output -passes='java-operation-lower<phase=0>' %t/throwing.ll 2>&1 | FileCheck %s --check-prefix=THROWING

; INVOKE: safepoint poll must be a direct call
; THROWING: safepoint poll must be nounwind

;--- address.ll
; Inspecting the address of the poll function does not call it.
declare hotspotcc void @jeandle.safepoint_poll() nounwind
@address = global i64 ptrtoint (ptr @jeandle.safepoint_poll to i64)

define void @direct_poll() {
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"() ]
  ret void
}

;--- invoke.ll
declare hotspotcc void @jeandle.safepoint_poll() nounwind
declare i32 @personality(...)

define void @invoke_poll() personality ptr @personality {
  invoke hotspotcc void @jeandle.safepoint_poll() [ "deopt"() ]
      to label %exit unwind label %catch
exit:
  ret void
catch:
  %exception = landingpad { ptr, i32 } cleanup
  resume { ptr, i32 } %exception
}

;--- throwing.ll
declare hotspotcc void @jeandle.safepoint_poll()

define void @throwing_poll() {
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"() ]
  ret void
}
