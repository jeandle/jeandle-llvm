; RUN: opt -S -passes=java-op-length-folding -verify-each %s | FileCheck %s

; The bottom select is shared by both parents, which are shared in turn.
declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare i32 @jeandle.arraylength(ptr addrspace(1))

; CHECK-LABEL: define i32 @constant(
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32 7
define i32 @constant(i1 %c, i1 %d, i1 %e, i32 %n) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %y = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %y
  %left = select i1 %d, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %right = select i1 %e, ptr addrspace(1) %y, ptr addrspace(1) %shared
  %a = select i1 %c, ptr addrspace(1) %left, ptr addrspace(1) %right
  %b = select i1 %c, ptr addrspace(1) %right, ptr addrspace(1) %left
  %root = select i1 %d, ptr addrspace(1) %a, ptr addrspace(1) %b
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  ret i32 %length
}

; CHECK-LABEL: define i32 @ssa(
; CHECK-NOT: call i32 @jeandle.arraylength
; CHECK: ret i32 %n
define i32 @ssa(i1 %c, i1 %d, i1 %e, i32 %n) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 %n, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %y = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 %n, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %y
  %left = select i1 %d, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %right = select i1 %e, ptr addrspace(1) %y, ptr addrspace(1) %shared
  %a = select i1 %c, ptr addrspace(1) %left, ptr addrspace(1) %right
  %b = select i1 %c, ptr addrspace(1) %right, ptr addrspace(1) %left
  %root = select i1 %d, ptr addrspace(1) %a, ptr addrspace(1) %b
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  ret i32 %length
}

; These inputs must remain opaque even when they appear under a shared merge.
; CHECK-LABEL: define i32 @distinct(
; CHECK: %length = call i32 @jeandle.arraylength
define i32 @distinct(i1 %c) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %other = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 8, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %other
  %l = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %r = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %shared
  %root = select i1 %c, ptr addrspace(1) %l, ptr addrspace(1) %r
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  ret i32 %length
}

; CHECK-LABEL: define i32 @argument(
; CHECK: %length = call i32 @jeandle.arraylength
define i32 @argument(i1 %c, ptr addrspace(1) %input) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %input
  %l = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %r = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %shared
  %root = select i1 %c, ptr addrspace(1) %l, ptr addrspace(1) %r
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  ret i32 %length
}

; CHECK-LABEL: define i32 @loaded(
; CHECK: %length = call i32 @jeandle.arraylength
define i32 @loaded(i1 %c, ptr %slot) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %unknown = load ptr addrspace(1), ptr %slot
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %unknown
  %l = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %r = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %shared
  %root = select i1 %c, ptr addrspace(1) %l, ptr addrspace(1) %r
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  ret i32 %length
}

; CHECK-LABEL: define i32 @undef_input(
; CHECK: %length = call i32 @jeandle.arraylength
define i32 @undef_input(i1 %c) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) undef
  %l = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %r = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %shared
  %root = select i1 %c, ptr addrspace(1) %l, ptr addrspace(1) %r
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  ret i32 %length
}

; CHECK-LABEL: define i32 @poison_input(
; CHECK: %length = call i32 @jeandle.arraylength
define i32 @poison_input(i1 %c) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) poison
  %l = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %x
  %r = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %shared
  %root = select i1 %c, ptr addrspace(1) %l, ptr addrspace(1) %r
  %length = call i32 @jeandle.arraylength(ptr addrspace(1) %root)
  ret i32 %length
}

; Reuse through transparent wrappers, but do not reuse the cached result for
; a nonzero or runtime offset of the same underlying merge.
; CHECK-LABEL: define i32 @wrapped_merges(
; CHECK-NOT: %ok = call
; CHECK: %offset = call i32 @jeandle.arraylength
; CHECK: %variable = call i32 @jeandle.arraylength
; CHECK: %sum = add i32 7, %offset
define i32 @wrapped_merges(i1 %c, i64 %i) {
  %x = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %y = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 7, i32 48, i32 16, i32 1000, i1 false, i1 false)
  %shared = select i1 %c, ptr addrspace(1) %x, ptr addrspace(1) %y
  %bc = bitcast ptr addrspace(1) %shared to ptr addrspace(1)
  %encoded = addrspacecast ptr addrspace(1) %bc to ptr addrspace(3)
  %decoded = addrspacecast ptr addrspace(3) %encoded to ptr addrspace(1)
  %fr = freeze ptr addrspace(1) %decoded
  %ident = getelementptr i8, ptr addrspace(1) %fr, i64 0
  %off = getelementptr i8, ptr addrspace(1) %shared, i64 1
  %var = getelementptr i8, ptr addrspace(1) %shared, i64 %i
  %yes = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %ident
  %no = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %off
  %maybe = select i1 %c, ptr addrspace(1) %shared, ptr addrspace(1) %var
  %ok = call i32 @jeandle.arraylength(ptr addrspace(1) %yes)
  %offset = call i32 @jeandle.arraylength(ptr addrspace(1) %no)
  %variable = call i32 @jeandle.arraylength(ptr addrspace(1) %maybe)
  %sum = add i32 %ok, %offset
  %result = add i32 %sum, %variable
  ret i32 %result
}

!java-method-compilation = !{}
