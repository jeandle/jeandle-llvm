; RUN: opt -S -passes="java-operation-lower<phase=0>,java-operation-deletion<after-inline>" -verify-each %s | FileCheck %s --check-prefix=EARLY --implicit-check-not=@gone0 --implicit-check-not=@gone1
; RUN: opt -S -passes="java-operation-lower<phase=0>,java-operation-deletion<before-o3>,java-operation-lower<phase=9>,java-operation-deletion" %s 2>&1 | FileCheck %s --implicit-check-not=@late --implicit-check-not=@gone

; RUN: opt -disable-output -passes="function(require<func-properties>),java-operation-deletion<before-o3>,function(print<func-properties>)" %s 2>&1 | FileCheck %s --check-prefix=PROPERTIES

; Keep late lookups and non-JavaOp roots while pruning unused templates.

@llvm.used = appending addrspace(1) global [2 x ptr] [ptr @late, ptr @ordinary], section "llvm.metadata"
@dispatch = global ptr @address_taken

define hotspotcc i32 @root(ptr addrspace(1) %p) #0 gc "hotspotgc" {
entry:
  %a = call i32 @gone0(i32 1, ptr addrspace(1) %p)
  ret i32 %a
}

define void @ordinary() { ret void }
define private void @address_taken() "lower-phase"="0" { ret void }
define private void @late() "lower-phase"="9" { ret void }
define private void @dead_kernel() "lower-phase"="1" {
  call void @survivor()
  call void @dead_helper()
  ret void
}
define private void @dead_helper() "lower-phase"="1" { ret void }
; EARLY: @llvm.used = appending addrspace(1) global [2 x ptr] [ptr @late, ptr @ordinary]
; EARLY: define hotspotcc i32 @root
; EARLY: define private void @late
; EARLY-NOT: @dead_

; gone0 is phase=0, called once by root. phase=0 lowering inlines it into root;
; it then has no callers and can be deleted.
define i32 @gone0(i32 %x, ptr addrspace(1) %p) #1 {
  ret i32 %x
}

; gone1 is phase=0 and calls gone0. phase=0 lowering transitively inlines gone0
; into gone1; gone1 itself has no callers. Deletion erases it.
define i32 @gone1(i32 %x, ptr addrspace(1) %p) #1 {
  %y = call i32 @gone0(i32 %x, ptr addrspace(1) %p)
  ret i32 %y
}

attributes #0 = { "noinline" }
attributes #1 = { "lower-phase"="0" "noinline" }

; CHECK: @llvm.used = appending addrspace(1) global [1 x ptr] [ptr @ordinary]
; CHECK: define hotspotcc i32 @root
; CHECK-NOT: @gone0
; CHECK-NOT: @gone1
; CHECK-NOT: @late
; CHECK: define private void @address_taken()
; CHECK-NOT: @late

; The dead kernel was the only IR caller of this external function.
; PROPERTIES-LABEL: Printing analysis results of CFA for function 'survivor':
; PROPERTIES: Uses: 1
define void @survivor() { ret void }
