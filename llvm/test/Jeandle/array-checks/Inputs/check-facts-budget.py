# Generate a receiver slice larger than the bounded fact query can certify.
print('define i1 @budget(ptr noundef nonnull %a, ptr noundef nonnull %b, i1 noundef %c) {')
last = '%a'
for i in range(80):
    print(f'  %s{i} = select i1 %c, ptr {last}, ptr %b')
    last = f'%s{i}'
print(f'  %ok = icmp ne ptr {last}, null')
print('  ret i1 %ok\n}')
print('!java-method-compilation = !{!0}\n!0 = !{}')
