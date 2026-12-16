from pathlib import Path
import re
import subprocess
import sys

opt, directory = sys.argv[1:]
out = Path(directory)
out.mkdir(parents=True, exist_ok=True)

# Existing min/max reductions can be flattened and re-expanded by SCEV.
# Keep the loop itself tiny, and measure growth after loop canonicalization.
cases = [
    ('small_minimum', 'length', 8, 0, True),
    ('large_length', 'length', 600, 0, False),
    ('large_method', 'length', 600, 9150, False),
    ('reserved_expansion', 'length', 64, 9835, False),
    ('large_start', 'start', 600, 0, False),
    ('large_limit', 'n', 600, 0, False),
]
failures = []
for name, bound, size, padding, admitted in cases:
    params = ['i32 noundef %start', 'i32 noundef %n',
              'i32 noundef range(i32 0, -2147483648) %length']
    params += [f'i32 noundef range(i32 0, -2147483648) %x{k}'
               for k in range(size)]
    reduction = []
    previous = '%x0'
    for k in range(1, size):
        reduction.append(f'%min{k} = call noundef range(i32 0, -2147483648) i32 @llvm.umin.i32(i32 {previous}, i32 %x{k})')
        previous = f'%min{k}'
    values = {'start': '%start', 'n': '%n', 'length': '%length'}
    values[bound] = previous
    entry = '\n '.join(reduction + [f'%pad{k} = add i32 %n, {k}'
                                      for k in range(padding)])
    source = f'''declare i32 @llvm.umin.i32(i32, i32)
define void @{name}({', '.join(params)}) {{
entry:
 {entry}
 %enter = icmp slt i32 {values['start']}, {values['n']}
 br i1 %enter, label %pre, label %exit
pre:
 br label %loop
loop:
 %i = phi i32 [{values['start']}, %pre], [%next, %body]
 %ok = icmp ult i32 %i, {values['length']}
 br i1 %ok, label %body, label %fail
body:
 %next = add i32 %i, 1
 %done = icmp eq i32 %next, {values['n']}
 br i1 %done, label %exit, label %loop, !prof !0
fail:
 ret void
exit:
 ret void
}}
!0 = !{{!"branch_weights", i32 5999, i32 6001}}
!java-method-compilation = !{{}}
'''
    (out/(name+'.ll')).write_text(source)
    bodies = []
    for stage, passes in [('before', 'loop-simplify,lcssa'),
                          ('after', 'loop-simplify,lcssa,jeandle-constrained-main-checks')]:
        target = out/(name+'-'+stage+'.ll')
        subprocess.run([opt, '-passes='+passes, '-verify-each', '-S',
                        str(out/(name+'.ll')), '-o', str(target)], check=True)
        bodies.append(re.search(r'^define .*?^}', target.read_text(), re.M | re.S).group())
    before, after = bodies
    counts = [sum(line.startswith('  ') and not line.lstrip().startswith(';')
                  for line in body.splitlines()) for body in bodies]
    changed = 'loop.peel:' in after
    if changed != admitted:
        failures.append(f'{name}: expected admitted={admitted}, got {changed}')
    if not admitted and before != after:
        failures.append(f'{name}: rejected loop must remain unchanged')
    if counts[1] - counts[0] > 512 or counts[1] > 10000:
        failures.append(f'{name}: instruction caps exceeded: {counts}')
    print(f'{name}: {counts[0]} -> {counts[1]}, admitted={changed}')
assert not failures, '\n'.join(failures)
print('bounded minimum admitted; expansion work and total IR reserved before mutation')
