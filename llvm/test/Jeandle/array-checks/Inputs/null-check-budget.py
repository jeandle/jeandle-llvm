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
print("!0 = !{i32 7}")
