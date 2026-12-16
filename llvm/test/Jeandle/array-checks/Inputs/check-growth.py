"""Check method-wide limits across affine cloning and two-copy unroll hints."""
import subprocess
import sys


def transform(passes, outer_state, padding):
    state = ", ".join(["i32 %n"] * outer_state)
    extra = "\n".join(f"  %x{i} = add i32 %n, {i}" for i in range(padding))
    source = f"""
declare void @jeandle.safepoint_poll()
define i32 @scan(ptr %head, i32 noundef %n, i32 noundef %offset) {{
entry:
  call void @jeandle.safepoint_poll() [ "deopt"({state}) ]
{extra}
  %enter = icmp sgt i32 %n, 0
  br i1 %enter, label %pre, label %done
pre:
  br label %loop
loop:
  %i = phi i32 [0, %pre], [%next, %body]
  %p = phi ptr [%head, %pre], [%link, %body]
  %index = add i32 %i, %offset
  %ok = icmp ult i32 %index, 100
  br i1 %ok, label %body, label %done
body:
  %link = load ptr, ptr %p, !jeandle.array.access !0
  call void @jeandle.safepoint_poll() [ "deopt"(i32 %i, ptr %p) ]
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, %n
  br i1 %again, label %loop, label %done, !prof !1
done:
  ret i32 0
}}
!0 = !{{i32 1}}
!1 = !{{!"branch_weights", i32 127, i32 1}}
!java-method-compilation = !{{}}
"""
    if passes.endswith("unroll-policy"):
        source = source.replace("icmp slt i32 %next, %n", "icmp ne ptr %link, null")
    return subprocess.run(
        [sys.argv[1], "-passes=" + passes, "-verify-each", "-S", "-"],
        input=source, stdout=subprocess.PIPE, text=True, check=True
    ).stdout


for passes, marker in [
    ("loop-simplify,lcssa,jeandle-affine-check-versioning", "loop.affine.fast"),
    ("jeandle-check-loop-unroll-policy", "llvm.loop.unroll.count"),
]:
    assert marker in transform(passes, 1, 0), passes
    for state, padding in [(16381, 0), (1, 9980)]:
        result = transform(passes, state, padding)
        assert marker not in result, (passes, state, padding)
        assert "br i1 %ok, label %body" in result
