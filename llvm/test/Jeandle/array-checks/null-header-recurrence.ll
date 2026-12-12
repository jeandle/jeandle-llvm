; RUN: opt -S -verify-each -passes=jeandle-null-check-elimination %s | FileCheck %s

; The non-null replacement proves the check on the next iteration, but
; threading it must not freeze the integer recurrence at its first update.
; CHECK-LABEL: @header_carried(
; CHECK: %k = phi i32 [ 0, %entry ], [ %inc, %pass ]
; CHECK: %inc = add i32 %k, 1
; CHECK: %result = phi i32 [ %inc, %check ]
; CHECK: br i1 %stop, label %exit, label %check

@nonnull = addrspace(1) global i32 0

define i32 @header_carried(ptr addrspace(1) noundef %initial, ptr addrspace(1) noundef nonnull %replacement) {
entry:
  br label %check
check:
  %p = phi ptr addrspace(1) [ %initial, %entry ], [ %replacement, %pass ]
  %k = phi i32 [ 0, %entry ], [ %inc, %pass ]
  %inc = add i32 %k, 1
  %seen = icmp ne ptr addrspace(1) %p, null
  br i1 %seen, label %pass, label %fail
pass:
  %result = phi i32 [ %inc, %check ]
  %old = load i32, ptr addrspace(1) @nonnull
  %new = add i32 %old, 1
  store i32 %new, ptr addrspace(1) @nonnull
  %stop = icmp eq i32 %new, 3
  br i1 %stop, label %exit, label %check
exit:
  ret i32 %result
fail:
  ret i32 -1
}

!java-method-compilation = !{}
