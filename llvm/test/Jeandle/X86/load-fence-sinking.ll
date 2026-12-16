; RUN: opt -S -passes='java-operation-lower<phase=1>,default<O3>' -verify-each %s | llc -O3 -mtriple=x86_64-unknown-linux-gnu | FileCheck %s
;
; A queue consumer must observe the slot before it validates the index.
; Only the success edge uses the item, so machine sinking is profitable.
declare hotspotcc void @jeandle.membar_acquire()
declare i32 @consume(i32)

define i32 @read_slot(ptr %base, ptr %items) {
; CHECK-LABEL: read_slot:
; CHECK: movl (%rdi),
; CHECK: movl (%rsi,{{.*}},4),
; CHECK: #MEMBARRIER
; CHECK: {{(movl|cmpl)}} {{.*}}(%r{{[a-z0-9]+}})
  %b = load atomic i32, ptr %base unordered, align 4
  %i = and i32 %b, 15
  %slot = getelementptr i32, ptr %items, i32 %i
  %item = load atomic i32, ptr %slot unordered, align 4
  call hotspotcc void @jeandle.membar_acquire()
  %check = load atomic i32, ptr %base unordered, align 4
  %changed = icmp ne i32 %check, %b
  br i1 %changed, label %retry, label %ok
ok:
  %x = call i32 @consume(i32 %item)
  ret i32 %x
retry:
  ret i32 0
}
