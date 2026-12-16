import pathlib
import subprocess
import sys

opt, source = sys.argv[1:]
text = pathlib.Path(source).read_text()
text = text[text.index("declare void @llvm.assume"):]
text = text.replace("declare void @probe() noduplicate",
                    "declare hotspotcc void @jeandle.safepoint_poll()")

# Place the poll before the check so it must be cloned even if the first
# iteration of the suffix fails the check and the suffix body disappears.
text = text.replace("  call void @probe()\n", "")
text = text.replace("  %ok = ", "  call void @probe()\n  %ok = ")

# A single instruction can carry more frame state than two loops may share.
for count, copies in [(2, 2), (8200, 1)]:
    state = ", ".join(["i32 %i"] * count)
    call = f'call hotspotcc void @jeandle.safepoint_poll() [ "deopt"({state}) ]'
    result = subprocess.run([opt, "-passes=jeandle-check-optimization",
                             "-verify-each", "-S", "-"],
                            input=text.replace("call void @probe()", call),
                            capture_output=True, text=True, check=True)
    assert result.stdout.count("call hotspotcc void @jeandle.safepoint_poll") == copies
