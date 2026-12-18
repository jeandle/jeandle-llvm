from pathlib import Path
import re
import subprocess
import sys

opt, lli, fixture, directory = sys.argv[1:]
out = Path(directory)
out.mkdir(parents=True, exist_ok=True)
source = Path(fixture).read_text().replace('declare void @effect(i64)', '''@hash = global i64 0
@effects = global i32 0
@fast = global i32 0
@slow = global i32 0
@fmt = private constant [18 x i8] c"%d:%lld:%d:%d:%d\\0A\\00"
declare i32 @printf(ptr, ...)
define void @effect(i64 %x) {
  %old = load i64, ptr @hash
  %mul = mul i64 %old, 131
  %new = add i64 %mul, %x
  store i64 %new, ptr @hash
  %count = load i32, ptr @effects
  %next = add i32 %count, 1
  store i32 %next, ptr @effects
  ret void
}''')
cases = []
for name in ('short_descending', 'single_trip'):
    for end in (-2147483648, -2147483647, -33, -17, -16, -15, -2, -1, 0, 1, 2147483647):
        for offset in (-2147483648, -1, 0, 1, 14, 15, 16, 2147483647):
            args = f'i32 {end}, i32 {offset}'
            if name == 'short_descending':
                args += ', i32 16'
            cases.append((name, args))
for end in (-17, -16, -1, 0):
    for offset in (-9223372036854775808, -1, 0, 15, 16, 9223372036854775807):
        for scale in (-9223372036854775808, -1, 0, 1, 9223372036854775807):
            cases.append(('short_wide_dynamic', f'i32 {end}, i64 {offset}, i64 {scale}'))
main = ['define i32 @main() {', 'entry:']
for n, (name, args) in enumerate(cases):
    main += ['store i64 0, ptr @hash', 'store i32 0, ptr @effects',
             'store i32 0, ptr @fast', 'store i32 0, ptr @slow',
             f'%r{n} = call i32 @{name}({args})',
             f'%h{n} = load i64, ptr @hash', f'%e{n} = load i32, ptr @effects',
             f'%f{n} = load i32, ptr @fast', f'%s{n} = load i32, ptr @slow',
             f'%p{n} = call i32 (ptr, ...) @printf(ptr @fmt, i32 %r{n}, i64 %h{n}, i32 %e{n}, i32 %f{n}, i32 %s{n})']
main += ['ret i32 0', '}']
source += '\n'.join(main) + '\n'
original, optimized = out / 'original.ll', out / 'optimized.ll'
original.write_text(source)
subprocess.run([opt, '-passes=loop-simplify,lcssa,jeandle-affine-check-versioning',
                '-verify-each', '-S', str(original), '-o', str(optimized)], check=True)
text = optimized.read_text()
assert 'loop.affine.fast:' in text, 'short-profile native-width guard was not selected'
assert '%ok.affine.slow = icmp ult i32' in text, 'checked fallback was lost'
# Record actual selection without changing the original body or failure path.
text, fast = re.subn(r'^(loop.affine.fast:.*)$', r'\1\n  store i32 1, ptr @fast', text, flags=re.M)
text, slow = re.subn(r'^(loop.affine.fast.affine.slow:.*)$', r'\1\n  store i32 1, ptr @slow', text, flags=re.M)
assert fast == slow and fast >= 1, (fast, slow)
optimized.write_text(text)
expected = subprocess.check_output([lli, str(original)], timeout=60)
actual = subprocess.check_output([lli, str(optimized)], timeout=60)
(out / 'original.txt').write_bytes(expected)
(out / 'optimized.txt').write_bytes(actual)
rows = [line.split(b':') for line in actual.splitlines()]
assert len(rows) == len(cases)
assert [row[:3] for row in rows] == [line.split(b':')[:3] for line in expected.splitlines()], 'result or partial effects changed'
assert any(row[3] == b'1' for row in rows), 'unchecked loop never executed'
assert any(row[4] == b'1' for row in rows), 'checked fallback never executed'
print('matched', len(cases), 'short-profile descending cases; fast and checked fallback executed')
