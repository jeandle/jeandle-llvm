; RUN: opt -passes=jeandle-oop-comparisons -verify-each -S %s | FileCheck %s
; RUN: sed 's/%ca = icmp ne ptr addrspace(3) %a/%ca = icmp ne ptr addrspace(1) %da/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s
; RUN: sed 's/i1 true, i1 false/i1 true, i1 true/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefix=WIDE
; RUN: sed 's/br i1 %cb/br i1 %choose/' %s | opt -passes=jeandle-oop-comparisons -verify-each -S | FileCheck %s --check-prefix=WIDE
;
; Both null guards can already be narrow before the pass starts. No
; comparison uses the merged result, only the return needs a wide value.
; CHECK-LABEL: @merge(
; CHECK-NOT: addrspacecast
; CHECK: %ca = icmp ne ptr addrspace(3) %a, null
; CHECK-NOT: addrspacecast
; CHECK: %cb = icmp ne ptr addrspace(3) %b, null
; CHECK: %m.narrow = phi ptr addrspace(3) [ %a, %left ], [ %b, %right ]
; CHECK-NEXT: call void @llvm.assume(i1 true) [ "nonnull"(ptr addrspace(3) %m.narrow) ]
; CHECK-NEXT: %m = addrspacecast ptr addrspace(3) %m.narrow to ptr addrspace(1)
; CHECK-NEXT: ret ptr addrspace(1) %m
; WIDE-LABEL: @merge(
; WIDE: %m = phi ptr addrspace(1) [ %da, %left ], [ %db, %right ]
; WIDE-NEXT: ret ptr addrspace(1) %m

target datalayout = "e-p:64:64-p1:64:64-p3:32:32"
define ptr addrspace(1) @merge(i1 %choose, ptr addrspace(3) %a, ptr addrspace(3) %b) #0 {
entry:
  br i1 %choose, label %left, label %right
left:
  %da = addrspacecast ptr addrspace(3) %a to ptr addrspace(1)
  %ca = icmp ne ptr addrspace(3) %a, null
  br i1 %ca, label %join, label %exit
right:
  %db = addrspacecast ptr addrspace(3) %b to ptr addrspace(1)
  %cb = icmp ne ptr addrspace(3) %b, null
  br i1 %cb, label %join, label %exit
join:
  %m = phi ptr addrspace(1) [ %da, %left ], [ %db, %right ]
  ret ptr addrspace(1) %m
exit:
  ret ptr addrspace(1) null
}
attributes #0 = { "java-method"="0" "use-compressed-oops" }
!java-method-compilation = !{!0}
!0 = !{i1 true, i1 false}
