# Keep the unrelated predicates live ahead of a widenable Java range check.
print('declare void @observe(i1)')
print('declare i1 @llvm.experimental.widenable.condition()')
print('define void @priority(i32 noundef %x) {')
for i in range(140):
    print(f'  %cmp{i} = icmp ult i32 %x, {i + 1}')
    print(f'  call void @observe(i1 %cmp{i})')
print('''  %idx = and i32 %x, 7
  %ok = icmp ult i32 %idx, 16, !jeandle.range.check !0
  %wc = call i1 @llvm.experimental.widenable.condition()
  %guard = and i1 %ok, %wc
  br i1 %guard, label %pass, label %fail, !jeandle.range.check !0
pass:
  ret void
fail:
  ret void
}
!java-method-compilation = !{!0}
!0 = !{i32 42}''')
