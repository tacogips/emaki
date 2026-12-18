"""Exercise the offsets used to inspect and mutate native movie fixtures."""
import struct
import unittest

import controls


def box(kind, payload):
    return struct.pack(">I4s", 8 + len(payload), kind) + payload


def movie(header):
    media = box(b"mdhd", header) + box(b"hdlr", bytes(8) + b"vide")
    return box(b"moov", box(b"mvhd", header) + box(b"trak", box(b"mdia", media)))


class HeaderFields(unittest.TestCase):
    def test_time_fields(self):
        for version, fmt, ticks in [(0, ">IIII", 601), (1, ">QQIQ", 2**33 + 7)]:
            with self.subTest(version=version):
                prefix = bytes([version, 0, 0, 0])
                data = movie(prefix + struct.pack(fmt, 17, 19, 600, ticks) + b"tail")
                self.assertEqual(controls.mvhd_timescale_duration(data), (600, ticks))
                field = controls.track_timescale_field(data, b"vide")
                self.assertEqual(field[1], 4)
                self.assertEqual(controls.field_value(data, field), 600)
                changed = controls.with_field(data, field, 601, "timescale")
                expected = movie(prefix + struct.pack(fmt, 17, 19, 601, ticks) + b"tail")
                self.assertEqual(changed[changed.index(b"trak"):], expected[expected.index(b"trak"):])
                self.assertEqual(controls.field_value(changed, controls.video_mdhd_duration_field(changed)), ticks)

    def test_truncated_duration_cannot_borrow_from_next_atom(self):
        for v, size in [(0, 20), (1, 32)]:
            for read in (controls.mvhd_timescale_duration, controls.video_mdhd_duration_field):
                with self.subTest(version=v, reader=read.__name__):
                    with self.assertRaisesRegex(RuntimeError, "truncated"):
                        read(movie(bytes([v]) + bytes(size - 2)))


if __name__ == "__main__":
    unittest.main()
