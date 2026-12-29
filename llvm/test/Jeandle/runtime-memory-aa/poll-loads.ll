; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes='loop-mssa(licm)' -S %s | FileCheck %s
; RUN: opt -verify-each -aa-pipeline=basic-aa -passes='loop-mssa(licm)' -S %s | FileCheck %s --check-prefix=BASE
; RUN: opt -verify-each -aa-pipeline=basic-aa,jeandle-runtime-memory-aa -passes=gvn -S %s | FileCheck %s --check-prefix=GVN
; RUN: opt -verify-each -aa-pipeline=basic-aa -passes=gvn -S %s | FileCheck %s --check-prefix=GVN-BASE
; RUN: opt -verify-each -aa-pipeline=jeandle-runtime-memory-aa -passes=dse -S %s | FileCheck %s --check-prefix=DSE
; RUN: opt -verify-each -aa-pipeline=jeandle-runtime-memory-aa -passes=aa-eval -print-all-alias-modref-info -disable-output %s 2>&1 | FileCheck %s --check-prefix=AA
;
; A safepoint poll lets the VM run a collection. The collector relocates every
; reference that is live across the poll and keeps the Java heap consistent with
; the relocated references, so compiled code observes the heap as read, not
; written. A poll therefore reads proven Java heap locations and writes none:
; loop-invariant loads leave polling loops, the poll remains a memory
; definition, and native memory keeps the conservative answer.

declare hotspotcc void @jeandle.safepoint_poll()
declare hotspotcc void @unknown()
@oop_handle_java.lang.Class_0 = external dso_local global ptr addrspace(1)

; A reference parameter.
; CHECK-LABEL: @parameter_root(
; CHECK: %limit = load atomic i32
; CHECK-NEXT: br label %loop
; CHECK-LABEL: loop:
; CHECK-NOT: load atomic
; CHECK: call hotspotcc void @jeandle.safepoint_poll
; BASE-LABEL: @parameter_root(
; BASE: loop:
; BASE: %limit = load atomic i32
define hotspotcc i32 @parameter_root(ptr addrspace(1) "java-klass"="1" %holder,
                                     i32 %n) #0 {
entry:
  %count = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; A reference field, read in the loop and followed into.
; CHECK-LABEL: @loaded_root(
; CHECK: %link = getelementptr inbounds i8
; CHECK: %object = load atomic ptr addrspace(1)
; CHECK: %count = getelementptr inbounds i8
; CHECK: %limit = load atomic i32
; CHECK-NEXT: br label %loop
; CHECK-LABEL: loop:
; CHECK-NOT: load atomic
; BASE-LABEL: @loaded_root(
; BASE: loop:
; BASE: %object = load atomic ptr addrspace(1)
; BASE: %limit = load atomic i32
define hotspotcc i32 @loaded_root(ptr addrspace(1) "java-klass"="1" %holder,
                                  i32 %n) #0 {
entry:
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %object = load atomic ptr addrspace(1),
      ptr addrspace(1) %link unordered, align 8
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; The same through a compressed reference field.
; CHECK-LABEL: @narrow_loaded_root(
; CHECK: %link = getelementptr inbounds i8
; CHECK: %narrow = load atomic ptr addrspace(3)
; CHECK: %object = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
; CHECK: %count = getelementptr inbounds i8
; CHECK: %limit = load atomic i32
; CHECK-NEXT: br label %loop
; CHECK-LABEL: loop:
; CHECK-NOT: load atomic
; BASE-LABEL: @narrow_loaded_root(
; BASE: loop:
; BASE: %narrow = load atomic ptr addrspace(3)
; BASE: %limit = load atomic i32
define hotspotcc i32 @narrow_loaded_root(ptr addrspace(1) "java-klass"="1" %holder,
                                         i32 %n) #0 {
entry:
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %narrow = load atomic ptr addrspace(3),
      ptr addrspace(1) %link unordered, align 4
  %object = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; A static field: the mirror is held by an oop handle.
; CHECK-LABEL: @static_root(
; CHECK: %mirror = load ptr addrspace(1), ptr @oop_handle_java.lang.Class_0
; CHECK: %slot = getelementptr inbounds i8
; CHECK: %narrow = load atomic ptr addrspace(3)
; CHECK: %array = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
; CHECK: %count = getelementptr inbounds i8
; CHECK: %limit = load atomic i32
; CHECK-NEXT: br label %loop
; CHECK-LABEL: loop:
; CHECK-NOT: load
; BASE-LABEL: @static_root(
; BASE: loop:
; BASE: %mirror = load ptr addrspace(1)
; BASE: %limit = load atomic i32
define hotspotcc i32 @static_root(i32 %n) #0 {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %mirror = load ptr addrspace(1), ptr @oop_handle_java.lang.Class_0, align 8
  %slot = getelementptr inbounds i8, ptr addrspace(1) %mirror, i64 112
  %narrow = load atomic ptr addrspace(3),
      ptr addrspace(1) %slot unordered, align 4
  %array = addrspacecast ptr addrspace(3) %narrow to ptr addrspace(1)
  %count = getelementptr inbounds i8, ptr addrspace(1) %array, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; A reference local of the frame an OSR entry resumes, read from the entry
; buffer.
; CHECK-LABEL: @osr_root(
; CHECK: %object = load atomic ptr addrspace(1)
; CHECK: %count = getelementptr inbounds i8
; CHECK: %limit = load atomic i32
; CHECK-NEXT: br label %loop
; CHECK-LABEL: loop:
; CHECK-NOT: load atomic
; BASE-LABEL: @osr_root(
; BASE: loop:
; BASE: %limit = load atomic i32
define hotspotcc i32 @osr_root(ptr %buffer, i32 %n) #1 {
entry:
  %slot = getelementptr inbounds i8, ptr %buffer, i64 96
  %object = load atomic ptr addrspace(1),
      ptr %slot unordered, align 8
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; The same reference, frozen by unswitching before its null comparison.
; CHECK-LABEL: @frozen_loaded_root(
; CHECK: %link = getelementptr inbounds i8
; CHECK: %frozen = freeze ptr addrspace(1) %object
; CHECK: %count = getelementptr inbounds i8
; CHECK: %limit = load atomic i32
; CHECK-NEXT: br label %loop
; CHECK-LABEL: loop:
; CHECK-NOT: load atomic
; BASE-LABEL: @frozen_loaded_root(
; BASE: loop:
; BASE: %object = load atomic ptr addrspace(1)
; BASE: %limit = load atomic i32
define hotspotcc i32 @frozen_loaded_root(ptr addrspace(1) "java-klass"="1" %holder,
                                         i32 %n) #0 {
entry:
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %object = load atomic ptr addrspace(1),
      ptr addrspace(1) %link unordered, align 8
  %frozen = freeze ptr addrspace(1) %object
  %count = getelementptr inbounds i8, ptr addrspace(1) %frozen, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; The same through a compressed reference field, frozen by unswitching
; before it is decoded.
; CHECK-LABEL: @frozen_narrow_loaded_root(
; CHECK: %link = getelementptr inbounds i8
; CHECK: %narrow = load atomic ptr addrspace(3)
; CHECK: %frozen = freeze ptr addrspace(3) %narrow
; CHECK: %object = addrspacecast ptr addrspace(3) %frozen to ptr addrspace(1)
; CHECK: %count = getelementptr inbounds i8
; CHECK: %limit = load atomic i32
; CHECK-NEXT: br label %loop
; CHECK-LABEL: loop:
; CHECK-NOT: load atomic
; BASE-LABEL: @frozen_narrow_loaded_root(
; BASE: loop:
; BASE: %narrow = load atomic ptr addrspace(3)
; BASE: %limit = load atomic i32
define hotspotcc i32 @frozen_narrow_loaded_root(ptr addrspace(1) "java-klass"="1" %holder,
                                                i32 %n) #0 {
entry:
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %narrow = load atomic ptr addrspace(3),
      ptr addrspace(1) %link unordered, align 4
  %frozen = freeze ptr addrspace(3) %narrow
  %object = addrspacecast ptr addrspace(3) %frozen to ptr addrspace(1)
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; The entry buffer is a reference source only for an OSR entry.
; CHECK-LABEL: @native_buffer_root(
; CHECK-LABEL: loop:
; CHECK: %limit = load atomic i32
; BASE-LABEL: @native_buffer_root(
define hotspotcc i32 @native_buffer_root(ptr %buffer, i32 %n) #0 {
entry:
  %slot = getelementptr inbounds i8, ptr %buffer, i64 96
  %object = load atomic ptr addrspace(1),
      ptr %slot unordered, align 8
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; A reference read from native memory.
; CHECK-LABEL: @native_root(
; CHECK: %object = load ptr addrspace(1), ptr %native
; CHECK: %count = getelementptr inbounds i8
; CHECK-LABEL: loop:
; CHECK: %limit = load atomic i32
; BASE-LABEL: @native_root(
define hotspotcc i32 @native_root(ptr addrspace(1) "java-klass"="1" %holder,
                                  ptr %native, i32 %n) #0 {
entry:
  %object = load ptr addrspace(1), ptr %native
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; A reference cast from a native address.
; CHECK-LABEL: @inttoptr_root(
; CHECK: %object = inttoptr i64 %address to ptr addrspace(1)
; CHECK: %count = getelementptr inbounds i8
; CHECK-LABEL: loop:
; CHECK: %limit = load atomic i32
; BASE-LABEL: @inttoptr_root(
define hotspotcc i32 @inttoptr_root(ptr addrspace(1) "java-klass"="1" %holder,
                                    i64 %address, i32 %n) #0 {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %object = inttoptr i64 %address to ptr addrspace(1)
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; A reference chosen between two proven references. The proof stops at the
; select, as it does at a PHI.
; CHECK-LABEL: @select_root(
; CHECK: %object = select i1 %choose, ptr addrspace(1) %holder, ptr addrspace(1) %other
; CHECK: %count = getelementptr inbounds i8
; CHECK-LABEL: loop:
; CHECK: %limit = load atomic i32
; BASE-LABEL: @select_root(
define hotspotcc i32 @select_root(ptr addrspace(1) "java-klass"="1" %holder,
                                  ptr addrspace(1) "java-klass"="1" %other,
                                  i1 %choose, i32 %n) #0 {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %object = select i1 %choose, ptr addrspace(1) %holder, ptr addrspace(1) %other
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; An encoded reference that was not read from the Java heap.
; CHECK-LABEL: @encoded_root(
; CHECK: %object = addrspacecast ptr addrspace(3) %encoded to ptr addrspace(1)
; CHECK: %count = getelementptr inbounds i8
; CHECK-LABEL: loop:
; CHECK: %limit = load atomic i32
; BASE-LABEL: @encoded_root(
define hotspotcc i32 @encoded_root(ptr addrspace(1) "java-klass"="1" %holder,
                                   ptr addrspace(3) %encoded, i32 %n) #0 {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %object = addrspacecast ptr addrspace(3) %encoded to ptr addrspace(1)
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; A native pointer read from a Java field and cast into a reference. The
; proof stops at the cast, which decodes no narrow reference.
; CHECK-LABEL: @native_cast_root(
; CHECK: %native = load atomic ptr
; CHECK: %object = addrspacecast ptr %native to ptr addrspace(1)
; CHECK: %count = getelementptr inbounds i8
; CHECK-LABEL: loop:
; CHECK: %limit = load atomic i32
; BASE-LABEL: @native_cast_root(
define hotspotcc i32 @native_cast_root(ptr addrspace(1) "java-klass"="1" %holder,
                                       i32 %n) #0 {
entry:
  %link = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 16
  %native = load atomic ptr, ptr addrspace(1) %link unordered, align 8
  %object = addrspacecast ptr %native to ptr addrspace(1)
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; A reference field reached through an offset that is not known to stay in
; the object.
; CHECK-LABEL: @noninbounds_root(
; CHECK-LABEL: loop:
; CHECK: %object = load atomic ptr addrspace(1)
; CHECK: %limit = load atomic i32
; BASE-LABEL: @noninbounds_root(
define hotspotcc i32 @noninbounds_root(ptr addrspace(1) "java-klass"="1" %holder,
                                       ptr %native, i64 %offset, i32 %n) #0 {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %link = getelementptr i8, ptr addrspace(1) %holder, i64 %offset
  %object = load atomic ptr addrspace(1),
      ptr addrspace(1) %link unordered, align 8
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %limit = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}

; Native memory may change at a poll.
; CHECK-LABEL: @native_location(
; CHECK-LABEL: loop:
; CHECK: %limit = load atomic i32, ptr %native
; BASE-LABEL: @native_location(
define hotspotcc i32 @native_location(ptr addrspace(1) "java-klass"="1" %holder,
                                      ptr %native, i32 %n) #0 {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 0, %entry ], [ %added, %loop ]
  %limit = load atomic i32, ptr %native unordered, align 4
  %added = add i32 %sum, %limit
  call hotspotcc void @jeandle.safepoint_poll()
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %loop, label %exit
exit:
  ret i32 %added
}


; A store that precedes the poll is read by the load that follows it.
; GVN-LABEL: @store_then_load(
; GVN: store atomic i32 %value
; GVN-NEXT: call hotspotcc void @jeandle.safepoint_poll
; GVN-NEXT: ret i32 %value
; GVN-BASE-LABEL: @store_then_load(
; GVN-BASE: store atomic i32 %value
; GVN-BASE-NEXT: call hotspotcc void @jeandle.safepoint_poll
; GVN-BASE-NEXT: %after = load atomic i32
; GVN-BASE-NEXT: ret i32 %after
define hotspotcc i32 @store_then_load(ptr addrspace(1) "java-klass"="1" %holder,
                                      ptr addrspace(1) "java-klass"="1" %node,
                                      i32 %value) #0 {
  %count = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  store atomic i32 %value, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @jeandle.safepoint_poll()
  %after = load atomic i32, ptr addrspace(1) %count unordered, align 4
  ret i32 %after
}


; The poll reads: a store it observes is not dead.
; DSE-LABEL: @observed_stores(
; DSE-NEXT: %count = getelementptr inbounds i8
; DSE: store atomic i32 1
; DSE-NEXT: call hotspotcc void @jeandle.safepoint_poll
; DSE-NEXT: store atomic i32 2
; DSE-NEXT: call hotspotcc void @jeandle.safepoint_poll
; DSE-NEXT: store atomic i32 3
define hotspotcc void @observed_stores(ptr addrspace(1) "java-klass"="1" %holder) #0 {
  %count = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  store atomic i32 1, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @jeandle.safepoint_poll()
  store atomic i32 2, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @jeandle.safepoint_poll()
  store atomic i32 3, ptr addrspace(1) %count unordered, align 4
  ret void
}


; AA-LABEL: Function: mod_ref
; AA-DAG: Just Ref: Ptr: i32* %count{{.*}}<-> {{.*}}@jeandle.safepoint_poll
; AA-DAG: Both ModRef: Ptr: ptr addrspace(1)* %slot{{.*}}<-> {{.*}}@jeandle.safepoint_poll
; AA-DAG: Both ModRef: Ptr: i32* %native.slot{{.*}}<-> {{.*}}@jeandle.safepoint_poll
; AA-DAG: Both ModRef: Ptr: i32* %count{{.*}}<-> {{.*}}@unknown
define hotspotcc void @mod_ref(ptr addrspace(1) "java-klass"="1" %holder,
                               ptr %buffer, ptr %native) #0 {
  %count = getelementptr inbounds i8, ptr addrspace(1) %holder, i64 12
  %native.slot = getelementptr inbounds i8, ptr %native, i64 96
  %slot = getelementptr inbounds i8, ptr %buffer, i64 96
  %a = load atomic i32, ptr addrspace(1) %count unordered, align 4
  %b = load atomic i32, ptr %native.slot unordered, align 4
  %c = load atomic ptr addrspace(1), ptr %slot unordered, align 8
  call hotspotcc void @unknown(ptr addrspace(1) %holder)
  call hotspotcc void @jeandle.safepoint_poll()
  ret void
}

; An oop handle is a Java heap location for the reference it holds. A part of
; the reference would not be relocated.
; AA-LABEL: Function: mod_ref_handle
; AA-DAG: Just Ref: Ptr: ptr addrspace(1)* @oop_handle_java.lang.Class_0{{.*}}<-> {{.*}}@jeandle.safepoint_poll
; AA-DAG: Both ModRef: Ptr: i8* @oop_handle_java.lang.Class_0{{.*}}<-> {{.*}}@jeandle.safepoint_poll
define hotspotcc void @mod_ref_handle() #0 {
  %mirror = load ptr addrspace(1), ptr @oop_handle_java.lang.Class_0, align 8
  %byte = load i8, ptr @oop_handle_java.lang.Class_0, align 1
  call hotspotcc void @jeandle.safepoint_poll()
  ret void
}

; A reference carried by a PHI is not traced back to its inputs.
; AA-LABEL: Function: mod_ref_phi
; AA-DAG: Both ModRef: Ptr: i32* %count{{.*}}<-> {{.*}}@jeandle.safepoint_poll
define hotspotcc void @mod_ref_phi(ptr addrspace(1) "java-klass"="1" %holder,
                                   ptr addrspace(1) "java-klass"="1" %other,
                                   i1 %choose) #0 {
entry:
  br i1 %choose, label %left, label %right
left:
  br label %merge
right:
  br label %merge
merge:
  %object = phi ptr addrspace(1) [ %holder, %left ], [ %other, %right ]
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %value = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @jeandle.safepoint_poll()
  ret void
}

; The buffer is a source of references only for an OSR entry: elsewhere the
; reference it holds is not proven, and the location is no Java heap location.
; AA-LABEL: Function: mod_ref_buffer
; AA-DAG: Both ModRef: Ptr: i32* %count{{.*}}<-> {{.*}}@jeandle.safepoint_poll
; AA-DAG: Both ModRef: Ptr: ptr addrspace(1)* %slot{{.*}}<-> {{.*}}@jeandle.safepoint_poll
define hotspotcc void @mod_ref_buffer(ptr %buffer) #0 {
  %slot = getelementptr inbounds i8, ptr %buffer, i64 96
  %object = load atomic ptr addrspace(1), ptr %slot unordered, align 8
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %a = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @jeandle.safepoint_poll()
  ret void
}

; The entry buffer is a source of references, not a Java heap location.
; AA-LABEL: Function: mod_ref_osr
; AA-DAG: Just Ref: Ptr: i32* %count{{.*}}<-> {{.*}}@jeandle.safepoint_poll
; AA-DAG: Both ModRef: Ptr: ptr addrspace(1)* %slot{{.*}}<-> {{.*}}@jeandle.safepoint_poll
define hotspotcc void @mod_ref_osr(ptr %buffer) #1 {
  %slot = getelementptr inbounds i8, ptr %buffer, i64 96
  %object = load atomic ptr addrspace(1), ptr %slot unordered, align 8
  %count = getelementptr inbounds i8, ptr addrspace(1) %object, i64 12
  %a = load atomic i32, ptr addrspace(1) %count unordered, align 4
  call hotspotcc void @jeandle.safepoint_poll()
  ret void
}

attributes #0 = { "java-method"="1" }
attributes #1 = { "java-method"="1" "jeandle.osr-entry" }
