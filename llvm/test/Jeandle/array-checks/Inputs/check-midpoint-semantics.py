"""Check native modular midpoint bounds and their necessary premises."""
for bits in range(2, 11):
    modulus = 1 << bits
    mask = modulus - 1
    for left in range(modulus):
        for right in range(modulus):
            average = ((left + right) & mask) >> 1
            assert average <= max(left, right), (bits, left, right)
            if left != right:
                assert average < max(left, right)
                assert ((left & right) + ((left ^ right) >> 1)) < max(left, right)
            if left <= right:
                middle = (left + (((right - left) & mask) >> 1)) & mask
                assert left <= middle <= right, (bits, left, right)
                if left < right:
                    assert middle < right

# Removing an endpoint bound, signed shifting, or losing endpoint order is unsafe.
assert ((0 + 30) & 31) >> 1 >= 10
assert ((12 + (((3 - 12) & 15) >> 1)) & 15) >= 13
signed_sum = (0x40000000 + 0x40000000) - (1 << 32)
assert signed_sum >> 1 < 0
assert ((0x40000000 + 0x40000000) & 0xffffffff) >> 1 < 0x40000001
assert 7 + 7 >= 8
narrow_middle = 128 + ((200 - 128) >> 1)
assert narrow_middle - 256 < 0
print("Native midpoint bounds and negative premises passed")
