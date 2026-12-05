# Verify the per-compilation regional work cap without a large repeated fixture.
import subprocess
import sys

count = 97
ir = '''declare noundef i1 @jeandle.loop.anchor.condition() nounwind willreturn memory(inaccessiblemem: readwrite)
declare i1 @llvm.experimental.widenable.condition()
declare i32 @llvm.experimental.deoptimize.i32(...)
define i32 @budget(ptr noundef %a, i32 %n) {
entry:
  br label %anchor0
'''
for k in range(count):
    successor = f"anchor{k + 1}" if k + 1 < count else "done"
    ir += f'''anchor{k}:
  %m{k} = call i1 @jeandle.loop.anchor.condition()
  br i1 %m{k}, label %loop{k}, label %anchor.fail{k}, !jeandle.loop.anchor !0
loop{k}:
  %i{k} = phi i32 [0, %anchor{k}], [%next{k}, %body{k}]
  %ok{k} = icmp ne ptr %a, null
  %wc{k} = call i1 @llvm.experimental.widenable.condition()
  %g{k} = and i1 %ok{k}, %wc{k}
  br i1 %g{k}, label %body{k}, label %fail
body{k}:
  %next{k} = add i32 %i{k}, 1
  %more{k} = icmp slt i32 %next{k}, %n
  br i1 %more{k}, label %loop{k}, label %{successor}
anchor.fail{k}:
  %r{k} = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -139) ["deopt"(i32 {k})]
  ret i32 %r{k}
'''
ir += '''done:
  ret i32 0
fail:
  %rf = call i32 (...) @llvm.experimental.deoptimize.i32(i32 -10) ["deopt"()]
  ret i32 %rf
}
!0 = !{i1 true, i32 0, i32 0}
'''
result = subprocess.run(
    [sys.argv[1], "-passes=jeandle-loop-check-anchor-absorption", "-verify-each",
     "-pass-remarks-missed=jeandle-loop-check-anchors", "-S", "-"],
    input=ir, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    check=True,
)
assert result.stdout.count("br i1 true, label %body") == 96, result.stdout
assert "br i1 %g96, label %body96, label %fail" in result.stdout
assert "analysis-budget" in result.stderr, result.stderr
