import os
import sys

import cv2
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from gauge_reader.find_needle import _needle_radial_angle
from gauge_reader.find_needle_radial import _robust_radial_angle
from gauge_reader.detector import GaugeDetector


def _needle_image(cx, cy, radius, angle, value=25, background=200):
    image = np.full((240, 320), background, dtype=np.uint8)
    end = (int(cx + radius * .8 * np.cos(np.deg2rad(angle))),
           int(cy + radius * .8 * np.sin(np.deg2rad(angle))))
    cv2.line(image, (cx, cy), end, value, 4)
    return image


def test_radial_sampling_does_not_treat_border_as_needle():
    # The gauge is close to the left edge, but the needle points inward.  A
    # clipped opposite ray must not win merely because border pixels repeat.
    gray = _needle_image(24, 120, 100, 0)
    angle, confidence = _needle_radial_angle(gray, 24, 120, 100, .3, .95)
    assert min(abs(angle), 360 - abs(angle)) < 12
    assert 0 <= confidence <= 1


def test_radial_confidence_is_low_for_uniform_image():
    gray = np.full((240, 320), 128, dtype=np.uint8)
    result = _robust_radial_angle(gray, 160, 120, 90, .3, .8)
    assert result is not None
    assert result[1] < .2


def test_radial_angle_uses_image_coordinate_quadrants():
    for expected in (0, 90, 180, 270):
        gray = _needle_image(160, 120, 90, expected)
        angle, confidence = _needle_radial_angle(gray, 160, 120, 90, .3, .8)
        error = abs(angle - expected) % 360
        assert min(error, 360 - error) < 8
        assert confidence > .2


def test_finalize_error_result_is_safe():
    detector = GaugeDetector()
    assert detector.finalize_result({"error": "no gauge"}, None, 1.0, {}) == {
        "error": "no gauge"
    }


def test_detector_rejects_near_flat_input_before_detection():
    frame = np.full((120, 160, 3), 82, dtype=np.uint8)
    frame[::8, ::8] = 87  # Sparse artifacts observed in the gray webcam frame.

    for method in ("radial", "auto", "line"):
        result = GaugeDetector({"detect_method": method}).detect(frame)
        assert result == {"error": "frame has insufficient visual detail"}


def test_detector_parses_string_booleans():
    detector = GaugeDetector({"use_clahe": "false", "use_roi": "TRUE",
                              "circle_adaptive_thresh": "0"})
    assert detector._config["use_clahe"] is False
    assert detector._config["use_roi"] is True
    assert detector._config["circle_adaptive_thresh"] is False
