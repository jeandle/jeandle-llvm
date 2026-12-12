# Unrelated dominating relations exhaust the query before its final mask proof.
print('declare void @observe(i1)')
print('define void @budget_exhausted(i32 noundef %x, i32 noundef %g) {')
print('entry:\n  br label %b0')
for i in range(40):
    print(f'b{i}:')
    for j in range(4):
        print(f'  %c{i}_{j} = icmp ule i32 %g, {4 * i + j + 1}')
    print(f'  %a{i} = and i1 %c{i}_0, %c{i}_1')
    print(f'  %z{i} = and i1 %c{i}_2, %c{i}_3')
    print(f'  %q{i} = and i1 %a{i}, %z{i}')
    target = f'b{i + 1}' if i < 39 else 'check'
    print(f'  br i1 %q{i}, label %{target}, label %exit')
print('check:\n  %idx = and i32 %x, 7\n  %ok = icmp ult i32 %idx, 16')
print('  call void @observe(i1 %ok)\n  br label %exit\nexit:\n  ret void\n}')
print('!java-method-compilation = !{!0}\n!0 = !{}')
