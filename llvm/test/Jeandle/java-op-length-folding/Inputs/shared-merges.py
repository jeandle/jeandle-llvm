# Every prefix of the same select chain reaches the root PHI.
print("""declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.arraylength(ptr addrspace(1))
!java-method-compilation = !{}""")

for count in (31, 32, 64):
    for order in ("forward", "reverse"):
        print(f"define i32 @{order}{count}(i32 %which, i1 %cond) {{")
        for name, length in (("a", 3), ("b", 7)):
            print(f"  %{name} = call hotspotcc ptr addrspace(1) @jeandle.new_array("
                  f"ptr inttoptr(i64 12345 to ptr), i32 {length}, i32 48, i32 16, "
                  "i32 100, i1 false, i1 false)")
        prev = "%a"
        for i in range(count):
            print(f"  %s{i} = select i1 %cond, ptr addrspace(1) {prev}, ptr addrspace(1) %b")
            prev = f"%s{i}"
        print("  switch i32 %which, label %e0 [")
        for i in range(1, count):
            print(f"    i32 {i}, label %e{i}")
        print("  ]")
        for i in range(count):
            print(f"e{i}:\n  br label %join")
        edges = [f"[ %s{i}, %e{i} ]" for i in range(count)]
        if order == "reverse":
            edges.reverse()
        print("join:\n  %obj = phi ptr addrspace(1) " + ", ".join(edges))
        for i in (1, 2):
            print(f"  %len{i} = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %obj)")
        print("  %sum = add i32 %len1, %len2\n  ret i32 %sum\n}")

# Bound wide graphs independently of depth. In the second case all switch
# edges have the same predecessor and operand, so only the edge budget binds.
for name, count in (("wide_nodes", 256), ("wide_edges", 1025)):
    print(f"define i32 @{name}(i32 %which, i1 %cond) {{\nentry:")
    for obj, length in (("a", 3), ("b", 7)):
        print(f"  %{obj} = call hotspotcc ptr addrspace(1) @jeandle.new_array("
              f"ptr inttoptr(i64 12345 to ptr), i32 {length}, i32 48, i32 16, "
              "i32 100, i1 false, i1 false)")
    distinct = name == "wide_nodes"
    for i in range(count if distinct else 1):
        print(f"  %s{i} = select i1 %cond, ptr addrspace(1) %a, ptr addrspace(1) %b")
    labels = [f"e{i}" if distinct else "join" for i in range(count)]
    print(f"  switch i32 %which, label %{labels[0]} [")
    for i in range(1, count):
        print(f"    i32 {i}, label %{labels[i]}")
    print("  ]")
    if distinct:
        for label in labels:
            print(f"{label}:\n  br label %join")
    edges = [f"[ %s{i}, %e{i} ]" if distinct else "[ %s0, %entry ]" for i in range(count)]
    print("join:\n  %obj = phi ptr addrspace(1) " + ", ".join(edges))
    print("  %len = call hotspotcc i32 @jeandle.arraylength(ptr addrspace(1) %obj)")
    print("  ret i32 %len\n}")
