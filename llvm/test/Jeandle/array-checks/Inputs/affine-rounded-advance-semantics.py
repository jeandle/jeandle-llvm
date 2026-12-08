from pathlib import Path
from itertools import product
import subprocess
import sys

opt, lli, directory = sys.argv[1:]
out = Path(directory)
out.mkdir(parents=True, exist_ok=True)
header = r'''@effects = global i32 0
@fmt = private constant [7 x i8] c"%d:%d\0A\00"
declare i32 @printf(ptr, ...)
'''
functions, cases = [], []
for step in (2, 4, -2, -4):
    predicates = ('slt', 'sle', 'ult', 'ule', 'ne') if step > 0 else ('sgt', 'sge', 'ugt', 'uge', 'ne')
    for pred in predicates:
        name = f'loop{len(functions)}'
        functions.append(f'''define i32 @{name}(i8 noundef %start, i8 noundef %limit, i32 noundef %offset, i32 noundef range(i32 0, -2147483648) %length) {{
entry:
  %enter = icmp {pred} i8 %start, %limit
  br i1 %enter, label %preheader, label %exit
preheader:
  br label %loop
loop:
  %i = phi i8 [ %start, %preheader ], [ %next, %body ]
  %index = phi i32 [ %offset, %preheader ], [ %index.next, %body ]
  %sum = phi i32 [ 0, %preheader ], [ %sum.next, %body ]
  %old = load i32, ptr @effects
  %effect = add i32 %old, 1
  store i32 %effect, ptr @effects
  %ok = icmp ult i32 %index, %length
  br i1 %ok, label %body, label %fail
body:
  %sum.next = add i32 %sum, %index
  %index.next = add i32 %index, {step}
  %next = add i8 %i, {step}
  %again = icmp {pred} i8 %next, %limit
  br i1 %again, label %loop, label %exit, !prof !0
fail:
  ret i32 %sum
exit:
  %result = phi i32 [ 0, %entry ], [ %sum.next, %body ]
  ret i32 %result
}}
''')
        for start, limit, offset in product((-128, -1, 0, 1, 127),
                                             (-128, -127, -3, 0, 3, 126, 127),
                                             (-2147483648, -1, 0, 15, 31, 32, 2147483647)):
            cases.append((name, start, limit, offset))
# Keep the native driver compact so JIT compilation does not grow with cases.
tables = '@functions = constant [20 x ptr] [' + ', '.join(f'ptr @loop{n}' for n in range(20)) + ']\n'
tables += '@starts = constant [5 x i8] [i8 -128, i8 -1, i8 0, i8 1, i8 127]\n'
tables += '@limits = constant [7 x i8] [i8 -128, i8 -127, i8 -3, i8 0, i8 3, i8 126, i8 127]\n'
tables += '@offsets = constant [7 x i32] [i32 -2147483648, i32 -1, i32 0, i32 15, i32 31, i32 32, i32 2147483647]\n'
main = r'''define i32 @main() {
entry:
  br label %cases
cases:
  %i = phi i64 [ 0, %entry ], [ %next, %cases ]
  %function.index = udiv i64 %i, 245
  %remainder = urem i64 %i, 245
  %start.index = udiv i64 %remainder, 49
  %remaining = urem i64 %remainder, 49
  %limit.index = udiv i64 %remaining, 7
  %offset.index = urem i64 %remaining, 7
  %function.address = getelementptr [20 x ptr], ptr @functions, i64 0, i64 %function.index
  %function = load ptr, ptr %function.address
  %start.address = getelementptr [5 x i8], ptr @starts, i64 0, i64 %start.index
  %start = load i8, ptr %start.address
  %limit.address = getelementptr [7 x i8], ptr @limits, i64 0, i64 %limit.index
  %limit = load i8, ptr %limit.address
  %offset.address = getelementptr [7 x i32], ptr @offsets, i64 0, i64 %offset.index
  %offset = load i32, ptr %offset.address
  store i32 0, ptr @effects
  %result = call i32 %function(i8 %start, i8 %limit, i32 %offset, i32 32)
  %effects = load i32, ptr @effects
  %print = call i32 (ptr, ...) @printf(ptr @fmt, i32 %result, i32 %effects)
  %next = add i64 %i, 1
  %again = icmp ult i64 %next, 4900
  br i1 %again, label %cases, label %exit
exit:
  ret i32 0
}
'''
source = header + tables + '\n'.join(functions) + main + '\n!0 = !{!"branch_weights", i32 127, i32 1}\n!java-method-compilation = !{}\n'
original, optimized = out / 'original.ll', out / 'optimized.ll'
original.write_text(source)
subprocess.run([opt, '-passes=loop-simplify,lcssa,jeandle-affine-check-versioning',
                '-verify-each', '-S', str(original), '-o', str(optimized)], check=True)
text = optimized.read_text()
assert text.count('%affine.advance = and') == 16, 'ordered exact rounded endpoints not generated'
for tag, path in [('original', original), ('optimized', optimized)]:
    result = subprocess.check_output([lli, str(path)], timeout=90)
    (out / (tag + '.txt')).write_bytes(result)
expected, actual = (out / 'original.txt').read_bytes(), (out / 'optimized.txt').read_bytes()
assert expected == actual, 'results or partial effects changed across ordered/NE and wrap boundaries'
assert len(actual.splitlines()) == len(cases)
print('matched', len(cases), 'signed/unsigned strict/inclusive/NE power-of-two cases; 16 rounded endpoint loops')
