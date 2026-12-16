from pathlib import Path
import subprocess
import sys
opt, directory = sys.argv[1:]
out = Path(directory); out.mkdir(parents=True, exist_ok=True)
functions = []
for name, state, outer, padding in [('small_state', 32, 0, 0), ('large_state', 1400, 0, 0), ('large_method_state', 100, 16100, 0), ('large_method_ir', 0, 0, 9900), ('many_exit_phis', 0, 0, 0)]:
    entry = ''
    if outer:
        entry += 'call void @poll() [ "deopt"(' + ', '.join(['i32 0'] * outer) + ') ]\n'
    entry += '\n'.join(f'%padding{k} = add i32 %n, {k}' for k in range(padding)) + '\n'
    call = 'call void @poll() [ "deopt"(' + ', '.join(['i32 %i'] * state) + ') ]' if state else ''
    functions.append(f'''define void @{name}(i32 noundef %start, i32 noundef %n, i32 noundef range(i32 0, -2147483648) %length) {{
entry:
 {entry}
 %enter = icmp slt i32 %start, %n
 br i1 %enter, label %pre, label %exit
pre:
 br label %loop
loop:
 %i = phi i32 [%start, %pre], [%next, %body]
 %ok = icmp ult i32 %i, %length
 br i1 %ok, label %body, label %fail
body:
 {call}
 %next = add i32 %i, 1
 %done = icmp eq i32 %next, %n
 br i1 %done, label %exit, label %loop, !prof !0
fail:
 call void @poll()
 ret void
exit:
 ret void
}}''')
functions[-1] = functions[-1].replace('fail:\n call void @poll()', 'fail:\n ' + '\n '.join(f'%out{k} = phi i32 [%i, %loop]' for k in range(17)) + '\n call void @poll() [ \"deopt\"(' + ', '.join(f'i32 %out{k}' for k in range(17)) + ') ]')
source = 'declare void @poll()\n' + '\n'.join(functions) + '\n!0 = !{!"branch_weights", i32 5999, i32 6001}\n!java-method-compilation = !{}\n'
(out/'input.ll').write_text(source)
subprocess.run([opt, '-passes=loop-simplify,lcssa,jeandle-constrained-main-checks', '-verify-each', '-S', str(out/'input.ll'), '-o', str(out/'output.ll')], check=True)
result = (out/'output.ll').read_text()
for name, expected in [('small_state', True), ('large_state', False), ('large_method_state', False), ('large_method_ir', False), ('many_exit_phis', False)]:
    body = result.split('@' + name + '(', 1)[1].split('\n}', 1)[0]
    assert ('llvm.umin' in body) == expected, name
    assert ('loop.peel:' in body) == expected, 'budget failure must not partially peel ' + name
    if not expected:
        assert '%ok = icmp ult' in body, 'original check missing ' + name
print('small state admitted; clone-state, method-state and method-IR and exit-PHI limits reject before mutation')
