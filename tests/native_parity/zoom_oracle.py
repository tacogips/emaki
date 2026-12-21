"""Independent camera expectations for the native zoom journey.

Coordinates are logical points; camera position is subtracted before scaling.
This module does not supply observations or assert native journey success.
"""
import math

CURSOR = (220.0, 230.0)
RED_CENTER = (260.0, 210.0)
PAN = (40.0, -20.0)
ZOOM = round(math.exp(0.2) * 10000) / 10000
BOUNDS = (210.0, 170.0, 710.0, 455.0)


def world_at(cursor, scale, translation):
    return tuple(cursor[i] / scale + translation[i] for i in range(2))


def fit_checks(scale, translation, viewport=(960.0, 640.0)):
    """Check measured Fit against the fixture's independently projected bounds."""
    values = (scale, *translation, *viewport)
    if not all(math.isfinite(v) for v in values) or scale <= 0 or min(viewport) <= 48:
        return False
    left, top, right, bottom = BOUNDS
    expected_scale = math.floor(min((viewport[0] - 48) / (right - left),
                                    (viewport[1] - 48) / (bottom - top)) * 10000) / 10000
    projected = ((left - translation[0]) * scale, (top - translation[1]) * scale,
                 (right - translation[0]) * scale, (bottom - translation[1]) * scale)
    return (abs(scale - expected_scale) <= 0.0001
            and abs((projected[0] + projected[2]) / 2 - viewport[0] / 2) <= 0.05
            and abs((projected[1] + projected[3]) / 2 - viewport[1] / 2) <= 0.05
            and min(projected[0], projected[1], viewport[0] - projected[2],
                    viewport[1] - projected[3]) >= 23.95)


def camera_checks(pan_scale, pan_translation, zoom_scale, zoom_translation,
                  reverse_scale, reverse_translation):
    """Evaluate measured cameras against fixed expectations, failing closed on NaNs."""
    values = (pan_scale, *pan_translation, zoom_scale, *zoom_translation,
              reverse_scale, *reverse_translation)
    if not all(math.isfinite(value) for value in values) or min(pan_scale, zoom_scale, reverse_scale) <= 0:
        return False
    near = lambda a, b, tolerance: abs(a - b) <= tolerance
    close_pair = lambda a, b, tolerance: all(near(x, y, tolerance) for x, y in zip(a, b))
    return (near(pan_scale, 1, 0.0001)
            and close_pair(pan_translation, PAN, 0.05)
            and close_pair(world_at(CURSOR, pan_scale, pan_translation), RED_CENTER, 0.05)
            and near(zoom_scale, ZOOM, 0.0001)
            and close_pair(world_at(CURSOR, zoom_scale, zoom_translation), RED_CENTER, 0.05)
            and near(reverse_scale, pan_scale, 0.0002)
            and close_pair(reverse_translation, pan_translation, 0.05))
