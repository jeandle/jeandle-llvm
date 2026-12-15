"""Generate Java guards after ordinary pointer comparisons."""

print("declare void @observe(i1)")
for count in (0, 128):
    noise = [f"ptr noundef %unused{i}" for i in range(count)]
    parameters = ", ".join(["ptr noundef %a", "ptr noundef %b", *noise])
    print(f"define i1 @guard_after_{count}({parameters}) {{")
    print("entry:")
    for i in range(count):
        print(f"  %test{i} = icmp ne ptr %unused{i}, null")
        print(f"  call void @observe(i1 %test{i})")
    print("""  %za = icmp eq ptr %a, null
  %zb = icmp eq ptr %b, null
  %both = and i1 %za, %zb
  br i1 %both, label %absent, label %present
present:
  %chosen = select i1 %za, ptr %b, ptr %a
  %check = icmp ne ptr %chosen, null, !jeandle.null.check !0
  br i1 %check, label %ok, label %absent, !jeandle.null.check !0
ok:
  ret i1 true
absent:
  ret i1 false
}""")
print("!java-method-compilation = !{!0}")
print("!0 = !{i1 true}")


# All edges from the same switch must agree even when the proof worklist
# covers only part of the incoming operands.
for kind, incoming in (("null", "%a"), ("roundtrip", "%decoded")):
    print(f"define ptr addrspace(1) @{kind}_edges(ptr addrspace(1) noundef %a, i32 %i) \"java-method\"=\"1\" {{")
    print("entry:")
    if kind == "roundtrip":
        print("  %encoded = addrspacecast ptr addrspace(1) %a to ptr addrspace(3)")
        print("  %decoded = addrspacecast ptr addrspace(3) %encoded to ptr addrspace(1)")
    print("""  %test = icmp eq ptr addrspace(1) %a, null
  br i1 %test, label %absent, label %present""")
    source, other = ("absent", "present") if kind == "null" else ("present", "absent")
    print(f"{source}:")
    print("  switch i32 %i, label %join [")
    for i in range(130):
        print(f"    i32 {i}, label %join")
    print("  ]")
    print(f"{other}:")
    print("  br label %join")
    print("join:")
    print("  %ptr = phi ptr addrspace(1) " +
          f"[ {incoming}, %{source} ], " * 131 + f"[ %a, %{other} ]")
    print("  ret ptr addrspace(1) %ptr")
    print("}")
