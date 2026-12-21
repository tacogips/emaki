"""Negative controls for the independent camera oracle."""
import unittest
from zoom_oracle import ZOOM, camera_checks, fit_checks


class ZoomOracleTest(unittest.TestCase):
    def test_fit_and_negative_controls(self):
        scale = 1.824
        translation = (460 - 480 / scale, 312.5 - 320 / scale)
        self.assertTrue(fit_checks(scale, translation))
        self.assertFalse(fit_checks(scale, (translation[0] + 1, translation[1])))
        self.assertFalse(fit_checks(1, translation))
        self.assertFalse(fit_checks(float('nan'), translation))

    def test_anchor_and_reverse(self):
        zoom_pan = (260 - 220 / ZOOM, 210 - 230 / ZOOM)
        args = (1, (40, -20), ZOOM, zoom_pan, 1, (40, -20))
        self.assertTrue(camera_checks(*args))
        self.assertFalse(camera_checks(1, (40, -20), ZOOM, (40, -20), 1, (40, -20)))
        self.assertFalse(camera_checks(1, (40, -20), ZOOM, zoom_pan, 1, (41, -20)))
        self.assertFalse(camera_checks(1, (40, -20), float('nan'), zoom_pan, 1, (40, -20)))
