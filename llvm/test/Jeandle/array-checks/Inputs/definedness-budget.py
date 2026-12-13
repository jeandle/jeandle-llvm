# The same preceding PHI reaches the next join through many different
# terminators. Counting distinct definitions misses the exponential fanout.
print("!java-method-compilation = !{}")
print("!0 = !{}")
print("declare void @effect(i32)")
for name, width in (("merged", 8), ("narrow", 2)):
    args = ", ".join(f"i32 noundef %key{i}" for i in range(5))
    attrs = "nonnull " if width == 2 else ""
    print(f"define i1 @{name}(ptr addrspace(1) noundef {attrs}%x, "
          f"ptr addrspace(1) noundef {attrs}%y, i32 noundef %len, {args}) {{")
    print("entry:")
    ref, index = "%x", "0"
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
    print(f"  %nonnull = icmp ne ptr addrspace(1) {ref}, null")
    if width > 2:
        print(f"  %bound = icmp ult i32 {index}, %len, !jeandle.range.check !0")
        print("  %both = and i1 %bound, %nonnull")
        print("  ret i1 %both")
    else:
        print("  ret i1 %nonnull")
    print("}")
