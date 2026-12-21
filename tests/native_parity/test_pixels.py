"""Independent controls for admitting captured geometry."""
import unittest

import run


class PixelChecksTest(unittest.TestCase):
    def frame(self):
        width, height = 240, 160
        pixels = bytearray(width * height * 4)
        # Logical viewport 960x640, identity camera: blue fixture bounds.
        for y in range(99, 114):
            for x in range(155, 178):
                i = (y * width + x) * 4
                pixels[i:i + 4] = b'\xff\x00\x00\xff'
        i = (57 * width + 55) * 4
        pixels[i:i + 4] = b'\x00\x00\xff\xff'
        return dict(width=width, height=height, viewport=(960, 640),
                    scale=1, pan=(0, 0), pixels=bytes(pixels))

    def test_geometry_and_missing_cursor_negative_control(self):
        frame = self.frame()
        self.assertTrue(run.pixel_checks(frame)[0])
        pixels = bytearray(frame['pixels'])
        i = (57 * frame['width'] + 55) * 4
        pixels[i:i + 4] = b'\x00' * 4
        frame['pixels'] = bytes(pixels)
        self.assertFalse(run.pixel_checks(frame)[0])

    def test_missing_node_rejected(self):
        frame = self.frame()
        frame['pixels'] = bytes(len(frame['pixels']))
        self.assertFalse(run.pixel_checks(frame)[0])

    def test_displaced_geometry_rejected_with_cursor_intact(self):
        frame = self.frame()
        # Keep the same blue area and red cursor pixel, but shift the node.
        pixels = bytearray(frame['pixels'])
        for y in range(99, 114):
            for x in range(155, 178):
                i = (y * frame['width'] + x) * 4
                pixels[i:i + 4] = b'\x00' * 4
            for x in range(165, 188):
                i = (y * frame['width'] + x) * 4
                pixels[i:i + 4] = b'\xff\x00\x00\xff'
        frame['pixels'] = bytes(pixels)
        self.assertFalse(run.pixel_checks(frame)[0])


if __name__ == '__main__':
    unittest.main()
