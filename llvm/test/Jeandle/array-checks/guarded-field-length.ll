; RUN: opt -passes='jeandle-array-length-optimization' -jeandle-vm-callback-log=%S/Inputs/guarded-field.cblog -verify-each -S %s | FileCheck %s
; RUN: sed 's/%live = and i1/%live = or i1/' %s | opt -passes=jeandle-array-length-optimization -jeandle-vm-callback-log=%S/Inputs/guarded-field.cblog -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/ "java-klass"="100"//' %s | opt -passes=jeandle-array-length-optimization -jeandle-vm-callback-log=%S/Inputs/guarded-field.cblog -verify-each -S | FileCheck %s --check-prefix=KEEP
; RUN: sed 's/dereferenceable_or_null(32)/dereferenceable_or_null(27)/' %s | opt -passes=jeandle-array-length-optimization -jeandle-vm-callback-log=%S/Inputs/guarded-field.cblog -verify-each -S | FileCheck %s --check-prefix=KEEP

target datalayout = "e-p3:32:32:32"
declare i32 @jeandle.arraylength(ptr addrspace(1))

; LICM can discard the source load's metadata before unswitch freezes the
; null test. The declared Java field and the non-null edge still identify
; a safe array header on the first entry into the fast loop.
define void @guarded_array_field(ptr addrspace(1) nonnull noundef "java-klass"="100" %holder, i1 %use) "java-method"="1" "use-compressed-oops" {
; CHECK-LABEL: define void @guarded_array_field(
; CHECK: preheader:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array){{$}}
entry:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 24
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %field unordered, align 4
  %array = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %null = icmp eq ptr addrspace(1) %array, null
  %cond = freeze i1 %null
  br i1 %cond, label %exit, label %preheader
preheader:
  br label %loop
loop:
  br i1 %use, label %read, label %exit
read:
  %length = call range(i32 1, 10) i32 @jeandle.arraylength(ptr addrspace(1) %array)
  br label %loop
exit:
  ret void
}

; The holder becomes nonnull on the edge into the inlined instance method.
; The unswitched nonnull field edge then permits a length read before the loop.
define void @guarded_argument(ptr addrspace(1) noundef align 8 dereferenceable_or_null(32) "java-klass"="100" %holder, i1 %enter, i1 %use) "java-method"="1" "use-compressed-oops" {
; CHECK-LABEL: define void @guarded_argument(
; CHECK: preheader:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
; KEEP-LABEL: define void @guarded_argument(
; KEEP: preheader:
; KEEP-NEXT: br label %loop
; KEEP: read:
; KEEP-NEXT: %length = call i32 @jeandle.arraylength
entry:
  %present = icmp ne ptr addrspace(1) %holder, null
  %live = and i1 %present, %enter
  br i1 %live, label %load, label %exit
load:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 24
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %field unordered, align 4
  %array = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %null = icmp eq ptr addrspace(1) %array, null
  %cond = freeze i1 %null
  br i1 %cond, label %exit, label %preheader
preheader:
  br label %loop
loop:
  br i1 %use, label %read, label %exit
read:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  br label %loop
exit:
  ret void
}

; A nonnull instance field declared as Object may never be used as an array.
define void @guarded_object_field(ptr addrspace(1) nonnull noundef "java-klass"="100" %holder, i1 %use) "java-method"="1" "use-compressed-oops" {
; CHECK-LABEL: define void @guarded_object_field(
; CHECK: preheader:
; CHECK-NEXT: br label %loop
; CHECK: read:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
entry:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %field unordered, align 4
  %array = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %null = icmp eq ptr addrspace(1) %array, null
  %cond = freeze i1 %null
  br i1 %cond, label %exit, label %preheader
preheader:
  br label %loop
loop:
  br i1 %use, label %read, label %exit
read:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  br label %loop
exit:
  ret void
}

; The null successor can exit the loop without accessing the array.
define void @nullable_array_field(ptr addrspace(1) nonnull noundef "java-klass"="100" %holder, i1 %use) "java-method"="1" "use-compressed-oops" {
; CHECK-LABEL: define void @nullable_array_field(
; CHECK: preheader:
; CHECK-NEXT: br label %loop
; CHECK: read:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
entry:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 24
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %field unordered, align 4
  %array = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %nonnull = icmp ne ptr addrspace(1) %array, null
  %cond = freeze i1 %nonnull
  br i1 %cond, label %exit, label %preheader
preheader:
  br label %loop
loop:
  br i1 %use, label %read, label %exit
read:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  br label %loop
exit:
  ret void
}

; A speculative nonnull assertion can make a null load poison. Freezing the
; comparison then chooses either successor independently of the field value.
define void @poison_field_load(ptr addrspace(1) nonnull noundef "java-klass"="100" %holder, i1 %use) "java-method"="1" "use-compressed-oops" {
; CHECK-LABEL: define void @poison_field_load(
; CHECK: preheader:
; CHECK-NEXT: br label %loop
; CHECK: read:
; CHECK-NEXT: %length = call i32 @jeandle.arraylength
entry:
  %field = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 24
  %narrow = load atomic ptr addrspace(3), ptr addrspace(1) %field unordered, align 4, !nonnull !0
  %array = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %null = icmp eq ptr addrspace(1) %array, null
  %cond = freeze i1 %null
  br i1 %cond, label %exit, label %preheader
preheader:
  br label %loop
loop:
  br i1 %use, label %read, label %exit
read:
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %array)
  br label %loop
exit:
  ret void
}

!java-method-compilation = !{!0}
!0 = !{}
