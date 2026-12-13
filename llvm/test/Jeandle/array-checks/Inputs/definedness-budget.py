# The same preceding PHI reaches the next join through many different
# terminators. Counting distinct definitions misses the exponential fanout.
import sys

print("!java-method-compilation = !{}")
print("!0 = !{}")
print("declare void @effect(i32)")


def start(name, width, index="0"):
    args = ", ".join(f"i32 noundef %key{i}" for i in range(5))
    attrs = "nonnull " if width == 2 else ""
    print(f"define i1 @{name}(ptr addrspace(1) noundef {attrs}%x, "
          f"ptr addrspace(1) noundef {attrs}%y, i32 noundef %len, {args}) {{")
    print("entry:")
    ref = "%x"
    for i in range(5):
        blocks = [f"b{i}_{j}" for j in range(width)]
        print(f"  switch i32 %key{i}, label %{blocks[0]} [")
        for j, block in enumerate(blocks[1:], 1):
            print(f"    i32 {j}, label %{block}")
        print("  ]")
        for j, block in enumerate(blocks):
            print(f"{block}:")
            print(f"  call void @effect(i32 {j})")
            print(f"  br label %join{i}")
        print(f"join{i}:")
        for ty, var, prev, alt in (("ptr addrspace(1)", "p", ref, "%y"),
                                   ("i32", "idx", index, "1")):
            edges = ", ".join(f"[ {prev if j else alt}, %{block} ]"
                              for j, block in enumerate(blocks))
            print(f"  %{var}{i} = phi {ty} {edges}")
        ref, index = f"%p{i}", f"%idx{i}"
    return ref, index


def checks(name, width):
    ref, index = start(name, width)
    print(f"  %nonnull = icmp ne ptr addrspace(1) {ref}, null")
    if width > 2:
        print(f"  %bound = icmp ult i32 {index}, %len, !jeandle.range.check !0")
        print("  %both = and i1 %bound, %nonnull")
        print("  ret i1 %both")
    else:
        print("  ret i1 %nonnull")
    print("}")


def initialized(name, width, source):
    ref, index = start(name, width, "%len")
    length = index if source == "length" else "%len"
    stored = ref if source == "stored" else "%x"
    slot = index if source == "slot" else "0"
    print(f"""  %array = call ptr addrspace(1) @jeandle.new_array(ptr null, i32 {length}, i32 0, i32 16, i32 0, i1 false, i1 false)
  %ok = icmp ne ptr addrspace(1) {stored}, null
  br i1 %ok, label %pre, label %fail
pre:
  %base = getelementptr i8, ptr addrspace(1) %array, i64 16
  br label %fill
fill:
  %i = phi i32 [ 0, %pre ], [ %next, %fill ]
  %offset = zext i32 %i to i64
  %dest = getelementptr ptr addrspace(1), ptr addrspace(1) %base, i64 %offset
  store ptr addrspace(1) {stored}, ptr addrspace(1) %dest, !jeandle.array.access !0
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, {length}
  br i1 %done, label %complete, label %fill
complete:
  %bounds = icmp ult i32 {slot}, {length}
  br i1 %bounds, label %read, label %fail
read:
  %idx = zext i32 {slot} to i64
  %src = getelementptr ptr addrspace(1), ptr addrspace(1) %base, i64 %idx
  %value = load ptr addrspace(1), ptr addrspace(1) %src, !jeandle.array.access !0
  %present = icmp ne ptr addrspace(1) %value, null
  ret i1 %present
fail:
  ret i1 false
}}""")


def invariant(name, width):
    ref, _ = start(name, width)
    print(f"""  %nonnull = icmp ne ptr addrspace(1) %x, null
  br i1 %nonnull, label %pre, label %done
pre:
  br label %loop
loop:
  %ok = call i1 @jeandle.array_store_check(ptr addrspace(1) {ref}, ptr addrspace(1) %x)
  br i1 %ok, label %loop, label %done
done:
  ret i1 false
}}""")


def affine(name, width):
    _, offset = start(name, width, "%key0")
    print(f"""  %enter = icmp sgt i32 %len, 0
  br i1 %enter, label %pre, label %exit
pre:
  br label %loop
loop:
  %i = phi i32 [ 0, %pre ], [ %next, %body ]
  %scaled = mul i32 %i, 3
  %index = add i32 {offset}, %scaled
  %ok = icmp ult i32 %index, 1024
  br i1 %ok, label %body, label %fail
body:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %len
  br i1 %more, label %loop, label %exit
fail:
  ret i1 false
exit:
  ret i1 true
}}""")


if len(sys.argv) == 1:
    checks("merged", 8)
    checks("narrow", 2)
else:
    print('declare ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)')
    print('declare i1 @jeandle.array_store_check(ptr addrspace(1), ptr addrspace(1)) nounwind "gc-leaf-function"')
    for width in (8, 2):
        for source in ("length", "stored", "slot"):
            initialized(f"init_{source}_{width}", width, source)
        invariant(f"invariant_{width}", width)
        affine(f"affine_{width}", width)
