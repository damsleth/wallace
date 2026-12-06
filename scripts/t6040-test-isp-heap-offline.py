#!/usr/bin/env python3
"""Synthetic w3 ADT/ISP heap fixture; host-only, no rig or hardware writes.

Run: python3 scripts/t6040-test-isp-heap-offline.py
This is not bootloader code and cannot authorize an ISP handoff.
"""

import struct
import unittest

# m1n1 w3 src/adt.h: phys, iova, remap, size, unk; two 32-byte records.
SEGMENT = struct.Struct("<QQQII")
TOP = 0x2000000
EXPECTED = ((0, 0x10000000000, 0xCA8000, 1),
            (0xCA8000, 0x10000CA8000, 0x1344000, 0))


def candidate_heap(chip, firmware, sensor, names, ranges):
    """Return the IOVA interval only for the exact documented candidate."""
    if (chip != 0x6040 or firmware != "26.5.2" or sensor != 5 or
            names != ("__TEXT", "__DATA") or len(ranges) != 2 * SEGMENT.size):
        return None
    segments = tuple(SEGMENT.iter_unpack(ranges))
    if any((iova, remap, size, flags) != expected or
           not phys or phys % 0x4000 or phys + size > 1 << 64
           for (phys, iova, remap, size, flags), expected in zip(segments, EXPECTED)):
        return None
    (p0, _, _, size0, _), (p1, iova, _, size1, _) = segments
    if p0 < p1 + size1 and p1 < p0 + size0:
        return None
    end = iova + size1
    if end != 0x1FEC000 or end >= TOP:
        return None
    return end, TOP - end


class HeapFixture(unittest.TestCase):
    def setUp(self):
        self.args = [0x6040, "26.5.2", 5, ("__TEXT", "__DATA"),
                     SEGMENT.pack(0x100000000, *EXPECTED[0]) +
                     SEGMENT.pack(0x102000000, *EXPECTED[1])]

    def test_candidate(self):
        self.assertEqual(candidate_heap(*self.args), (0x1FEC000, 0x14000))

    def test_wrong_identity_or_truncated_property(self):
        for index, value in ((0, 0x6041), (1, "26.6.2"), (2, 4),
                             (3, ("__DATA", "__TEXT")), (4, self.args[4][:-1])):
            args = self.args.copy()
            args[index] = value
            self.assertIsNone(candidate_heap(*args))

    def test_changed_or_unsafe_segments(self):
        for first, second in (
                (SEGMENT.pack(0x100000000, *EXPECTED[0]), SEGMENT.pack(0x100000000, *EXPECTED[1])),
                (SEGMENT.pack(1, *EXPECTED[0]), SEGMENT.pack(0x102000000, *EXPECTED[1])),
                (SEGMENT.pack(0x100000000, *EXPECTED[0]), SEGMENT.pack(0xFFFFFFFFFFFFC000, *EXPECTED[1])),
                (SEGMENT.pack(0x100000000, *EXPECTED[0]), SEGMENT.pack(0x102000000, 0xCA8000, 0x10000CA8000, 0x1348000, 0))):
            self.args[4] = first + second
            self.assertIsNone(candidate_heap(*self.args))


if __name__ == "__main__":
    unittest.main()
