; RUN: opt -S -verify-each -passes='safepoint-poll-elimination<after-strip-mining>' -jeandle-loop-strip-mining-iter=1000 %s | FileCheck %s --check-prefixes=CHECK,DROP
; RUN: sed 's/i64 1000)/i64 1001)/' %s | opt -S -verify-each -passes='safepoint-poll-elimination<after-strip-mining>' -jeandle-loop-strip-mining-iter=1000 | FileCheck %s --check-prefixes=CHECK,KEEP
; RUN: sed 's/add i32 %iv, 1/add i32 %iv, 2/' %s | opt -S -verify-each -passes='safepoint-poll-elimination<after-strip-mining>' -jeandle-loop-strip-mining-iter=1000 | FileCheck %s --check-prefixes=CHECK,KEEP
; RUN: sed 's/add i32 %base, %chunk/add i32 %n, %chunk/' %s | opt -S -verify-each -passes='safepoint-poll-elimination<after-strip-mining>' -jeandle-loop-strip-mining-iter=1000 | FileCheck %s --check-prefixes=CHECK,KEEP
; RUN: sed 's/i32 noundef %n/i32 %n/' %s | opt -S -verify-each -passes='safepoint-poll-elimination<after-strip-mining>' -jeandle-loop-strip-mining-iter=1000 | FileCheck %s --check-prefixes=CHECK,KEEP

; The post-tested inner loop advances at least once even for an empty chunk.
; CHECK-LABEL: define void @unit_step(
; CHECK: inner:
; DROP-NOT: call hotspotcc void @jeandle.safepoint_poll()
; KEEP: call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
; CHECK: poll:
; CHECK: call hotspotcc void @jeandle.safepoint_poll() #[[OUTER:[0-9]+]] [ "deopt"(i32 %end) ]
; CHECK: attributes #[[OUTER]] = { "jeandle.strip-mined-poll" }

declare hotspotcc void @jeandle.safepoint_poll()
declare i64 @llvm.umin.i64(i64, i64)
declare i32 @llvm.smax.i32(i32, i32)

define void @unit_step(i32 noundef %n, ptr %out) "java-method" {
entry:
  %wide = zext i32 %n to i64
  br label %outer
outer:
  %base = phi i32 [0, %entry], [%end, %poll]
  %start = zext i32 %base to i64
  %distance = sub nsw i64 %wide, %start
  %cap = call i64 @llvm.umin.i64(i64 %distance, i64 1000)
  %chunk = trunc nuw nsw i64 %cap to i32
  %clamp = add i32 %base, %chunk
  %one = add i32 %base, 1
  %end = call i32 @llvm.smax.i32(i32 %clamp, i32 %one)
  br label %inner
inner:
  %iv = phi i32 [%base, %outer], [%next, %inner]
  store volatile i32 %iv, ptr %out
  %next = add i32 %iv, 1
  call hotspotcc void @jeandle.safepoint_poll() [ "deopt"(i32 %next) ]
  %done = icmp eq i32 %next, %end
  br i1 %done, label %poll, label %inner
poll:
  call hotspotcc void @jeandle.safepoint_poll() "jeandle.strip-mined-poll" ["deopt"(i32 %end)]
  %more = icmp slt i32 %end, %n
  br i1 %more, label %outer, label %exit
exit:
  ret void
}
!java-method-compilation = !{}
