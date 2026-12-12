; RUN: sed '/^define /s/ "use-compressed-oops"//' %s | opt -passes='jeandle-oop-comparisons,function(jeandle-null-check-elimination)' -verify-each -S | FileCheck %s --check-prefix=NARROW
; RUN: sed 's/^!0 = !{i1 true}/!0 = !{i1 false}/' %s | opt -passes='jeandle-oop-comparisons,function(jeandle-null-check-elimination)' -verify-each -S | FileCheck %s --check-prefix=WIDE
; RUN: sed 's/^!java-method-compilation = !{!0}/!java-method-compilation = !{}/' %s | opt -passes='jeandle-oop-comparisons,function(jeandle-null-check-elimination)' -verify-each -S | FileCheck %s --check-prefix=NARROW
; RUN: sed -e '/^define /s/ "use-compressed-oops"//' -e 's/^!0 = !{i1 true}/!0 = !{}/' %s | opt -passes='jeandle-oop-comparisons,function(jeandle-null-check-elimination)' -verify-each -S | FileCheck %s --check-prefix=WIDE

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"

define i1 @field(ptr addrspace(1) %slot) {
; NARROW-LABEL: @field(
; NARROW: icmp eq ptr addrspace(3) %n, null
; WIDE-LABEL: @field(
; WIDE: icmp eq ptr addrspace(1) %w, null
  %n = load atomic ptr addrspace(3), ptr addrspace(1) %slot unordered, align 4
  %w = addrspacecast ptr addrspace(3) %n to ptr addrspace(1)
  %cmp = icmp eq ptr addrspace(1) %w, null
  ret i1 %cmp
}

define ptr addrspace(3) @guard(ptr addrspace(1) noundef %w) "java-method"="0" "use-compressed-oops" {
; NARROW-LABEL: @guard(
; NARROW: zero:
; NARROW-NEXT: ret ptr addrspace(3) null
; WIDE-LABEL: @guard(
; WIDE: zero:
; WIDE-NEXT: ret ptr addrspace(3) %n
  %n = addrspacecast ptr addrspace(1) %w to ptr addrspace(3)
  %empty = icmp eq ptr addrspace(1) %w, null
  br i1 %empty, label %zero, label %other
zero:
  ret ptr addrspace(3) %n
other:
  ret ptr addrspace(3) %n
}

!java-method-compilation = !{!0}
!0 = !{i1 true}
