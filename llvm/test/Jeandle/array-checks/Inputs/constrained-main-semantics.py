from pathlib import Path
import re
import subprocess
import sys

opt, lli, fixture, directory = sys.argv[1:]
out = Path(directory)
out.mkdir(parents=True, exist_ok=True)
source = Path(fixture).read_text().replace('declare void @effect(i32)', r'''
@a = global [8 x i32] [i32 2147483647, i32 -2147483648, i32 3, i32 -7, i32 23, i32 11, i32 2147483647, i32 123]
@b = global [8 x i32] zeroinitializer
@observed = global i32 0
@fast = global i32 0
@slow = global i32 0
@fmt = private constant [16 x i8] c"%d:%d:%d:%d:%d\0A\00"
declare i32 @printf(ptr, ...)
define void @effect(i32 %v) {
  %old = load i32, ptr @observed
  %mul = mul i32 %old, 131
  %new = add i32 %mul, %v
  store i32 %new, ptr @observed
  ret void
}
''')
edges = [-2147483648, -2147483647, -7, -1, 0, 1, 2, 7, 8, 9, 2147483646, 2147483647]
cases = [(start, n, a, b) for start in edges for n in edges for a in [0, 2, 8] for b in [0, 2, 8]]
main = ['define void @probe(i32 %start, i32 %n, i32 %alen, i32 %blen) {', 'entry:']
row = 0
for start, n, a, b in [('%start', '%n', '%alen', '%blen')]:
    for function in ['single', 'two', 'two_prefix']:
        tag = str(row)
        main += ['store i32 17, ptr @observed', 'store i32 0, ptr @fast', 'store i32 0, ptr @slow']
        for j in range(8):
            main.append(f'store i32 1515870810, ptr getelementptr ([8 x i32], ptr @b, i64 0, i64 {j})')
        args = f'i32 {start}, i32 {n}, i32 {a}, '
        args += 'ptr @a' if function == 'single' else f'i32 {b}, ptr @a, ptr @b'
        main += [f'%r{tag} = call i32 @{function}({args})', f'%o{tag} = load i32, ptr @observed']
        for j in range(8):
            main.append(f'%b{tag}_{j} = load i32, ptr getelementptr ([8 x i32], ptr @b, i64 0, i64 {j})')
            previous = '0' if j == 0 else f'%h{tag}_{j-1}'
            main.append(f'%m{tag}_{j} = mul i32 {previous}, 131')
            main.append(f'%h{tag}_{j} = add i32 %m{tag}_{j}, %b{tag}_{j}')
        main += [f'%f{tag} = load i32, ptr @fast', f'%s{tag} = load i32, ptr @slow',
                 f'%p{tag} = call i32 (ptr, ...) @printf(ptr @fmt, i32 %r{tag}, i32 %o{tag}, i32 %h{tag}_7, i32 %f{tag}, i32 %s{tag})']
        row += 1
main += ['ret void', '}']
size = len(cases)
source += '@cases = constant [' + str(size) + ' x [4 x i32]] [' + ','.join('[4 x i32] [' + ','.join('i32 ' + str(v) for v in case) + ']' for case in cases) + ']\n'
main += ['define i32 @main() {', 'entry:', 'br label %loop', 'loop:', '%i = phi i64 [0, %entry], [%next, %loop]']
for j in range(4):
    main += [f'%p{j} = getelementptr [{size} x [4 x i32]], ptr @cases, i64 0, i64 %i, i64 {j}', f'%v{j} = load i32, ptr %p{j}']
main += ['call void @probe(i32 %v0, i32 %v1, i32 %v2, i32 %v3)', '%next = add i64 %i, 1', f'%again = icmp ult i64 %next, {size}', 'br i1 %again, label %loop, label %exit', 'exit:', 'ret i32 0', '}']
row *= size
source += '\n'.join(main) + '\n'
original, optimized = out / 'original.ll', out / 'optimized.ll'
original.write_text(source)
subprocess.run([opt, '-passes=loop-simplify,lcssa,jeandle-constrained-main-checks,instcombine,simplifycfg', '-verify-each', '-S', str(original), '-o', str(optimized)], check=True)
text = optimized.read_text()
text, fast = re.subn(r'^(loop:.*)$', r'\1\n  store i32 1, ptr @fast', text, flags=re.M)
text, slow = re.subn(r'^((?:loop|other)\.postloop:.*)$', r'\1\n  store i32 1, ptr @slow', text, flags=re.M)
assert slow >= 1, 'checked recovery prefix must be present'
# Insert instrumentation after PHIs to keep SSA valid.
text = re.sub(r'((?:loop|other)(?:\.postloop)?:[^\n]*\n)(  store i32 1, ptr @(?:fast|slow)\n)((?:  %[^\n]* = phi [^\n]*\n)+)', r'\1\3\2', text)
optimized.write_text(text)
expected = subprocess.check_output([lli, str(original)], timeout=120)
actual = subprocess.check_output([lli, str(optimized)], timeout=120)
(out / 'original.txt').write_bytes(expected)
(out / 'optimized.txt').write_bytes(actual)
rows = [line.split(b':') for line in actual.splitlines()]
assert len(rows) == row
assert [r[:3] for r in rows] == [r.split(b':')[:3] for r in expected.splitlines()], 'result, deopt value, or partial stores changed'
assert any(r[3] == b'1' for r in rows), 'main never executed'
assert any(r[4] == b'1' for r in rows), 'checked recovery never executed'
print('matched', row, 'OSR-start/limit/length cases with overflow, prefix and later-array state; main and recovery executed')
