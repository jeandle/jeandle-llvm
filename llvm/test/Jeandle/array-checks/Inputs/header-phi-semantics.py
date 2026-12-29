"""Check the header-PHI bound and its necessary premises in native modular arithmetic."""

ALL_PREMISES = {"nonnegative", "limit", "entry", "nowrap", "unit_ne"}


def signed(value, bits):
    return value - (1 << bits) if value >= (1 << (bits - 1)) else value


def proves_bound(bits, start, limit, step, length, latch, premises=ALL_PREMISES):
    """The premises of the bounded-induction proof, then every reached iteration."""
    if "nonnegative" in premises and min(signed(start, bits), signed(step, bits),
                                         signed(limit, bits)) < 0:
        return None
    if "limit" in premises and signed(limit, bits) > signed(length, bits):
        return None
    # Entry test: signed order, or unsigned order under a nonnegative limit.
    if "entry" in premises and not (signed(start, bits) < signed(limit, bits) or
                                    start < limit and signed(limit, bits) >= 0):
        return None
    # The greatest possible last update stays in the signed range.
    if "nowrap" in premises and signed(limit, bits) - 1 + signed(step, bits) > (1 << (bits - 1)) - 1:
        return None
    if "unit_ne" in premises and latch == "ne" and step != 1:
        return None
    index = start
    for _ in range(1 << bits):
        if not index < length:
            return False
        following = (index + step) & ((1 << bits) - 1)
        if latch == "ne":
            done = following == limit
        else:
            done = not signed(following, bits) < signed(limit, bits)
        if done:
            return True
        index = following
    return True


for bits in (3, 4, 5):
    for start in range(1 << bits):
        for limit in range(1 << bits):
            for step in range(1 << bits):
                for length in range(1 << bits):
                    for latch in ("slt", "ne"):
                        assert proves_bound(bits, start, limit, step, length, latch) is not False, (
                            bits, start, limit, step, length, latch)

# X >>u K <=u X for every shift below the bit width.
for bits in range(1, 7):
    for value in range(1 << bits):
        for shift in range(bits):
            assert (value >> shift) <= value

# Each premise alone admits an out-of-bounds iteration.
assert proves_bound(32, 0x7FFFFFFF, 0, 1, 0, "slt", ALL_PREMISES - {"entry"}) is False
assert proves_bound(32, 0, 5, 1, 3, "slt", ALL_PREMISES - {"limit"}) is False
assert proves_bound(32, 0x7FFFFFFE, 0x7FFFFFFF, 2, 0x7FFFFFFF, "slt", ALL_PREMISES - {"nowrap"}) is False
assert proves_bound(32, 0, 3, 2, 3, "ne", ALL_PREMISES - {"unit_ne"}) is False
assert proves_bound(32, 0xFFFFFFFF, 1, 1, 1, "slt", ALL_PREMISES - {"nonnegative"}) is False
assert proves_bound(32, 0, 1, 0xFFFFFFFF, 1, "slt", ALL_PREMISES - {"nonnegative"}) is False
# A nonnegative limit makes the unsigned entry test sufficient.
assert proves_bound(32, 7, 9, 1, 9, "slt") is True
print("Header-PHI bound and negative premises passed")
