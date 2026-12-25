"""Focused regression coverage for detector routing and config behavior."""

import os
import sys
from unittest.mock import Mock

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from test_detector import make_default_config


def _nonflat_frame():
    # These tests stub the vision stages, but still exercise the input guard.
    return np.broadcast_to(np.arange(320, dtype=np.uint16)[None, :, None] // 2,
                           (240, 320, 3)).astype(np.uint8)


def _stub_detector(monkeypatch, overrides=None):
    from gauge_reader import detector as detector_module

    cfg = make_default_config(overrides)
    # Keep the pipeline deterministic and test routing/config behavior rather
    # than OpenCV's image-dependent center and needle heuristics.
    monkeypatch.setattr(detector_module, "preprocess", lambda image, **kwargs: image.copy())
    monkeypatch.setattr(
        detector_module, "find_gauge_center",
        lambda image, **kwargs: (100, 100, 40),
    )
    monkeypatch.setattr(
        detector_module, "find_gauge_center_legacy",
        lambda image, **kwargs: (100, 100, 40),
    )
    monkeypatch.setattr(
        detector_module, "find_needle_angle",
        lambda *args, **kwargs: {
            "angle": 90.0,
            "radial_confidence": 0.8,
            "line_confidence": 0.6,
            "strategy_consensus": 0.7,
        },
    )
    monkeypatch.setattr(detector_module, "_robust_radial_angle", lambda *args, **kwargs: (90.0, 0.5))
    return detector_module.GaugeDetector(cfg), detector_module


def test_use_clahe_boolean_is_forwarded_to_preprocess(monkeypatch):
    from gauge_reader import detector as detector_module

    calls = []
    monkeypatch.setattr(
        detector_module, "preprocess",
        lambda image, **kwargs: (calls.append(kwargs) or image.copy()),
    )
    monkeypatch.setattr(detector_module, "find_gauge_center", lambda image, **kwargs: (100, 100, 40))
    monkeypatch.setattr(detector_module, "find_needle_angle", lambda *a, **k: {
        "angle": 90.0, "radial_confidence": 1.0,
        "line_confidence": 1.0, "strategy_consensus": 1.0,
    })

    for enabled in (True, False):
        detector = detector_module.GaugeDetector(make_default_config({"use_clahe": enabled}))
        result = detector.detect(_nonflat_frame())
        assert result["error"] is None
        assert calls[-1]["clahe"] is enabled


def test_radial_and_auto_methods_select_distinct_needle_paths(monkeypatch):
    detector, module = _stub_detector(monkeypatch)
    auto_needle = Mock(return_value={
        "angle": 90.0, "radial_confidence": 0.8,
        "line_confidence": 0.6, "strategy_consensus": 0.7,
    })
    radial_needle = Mock(return_value=(90.0, 0.5))
    monkeypatch.setattr(module, "find_needle_angle", auto_needle)
    monkeypatch.setattr(module, "_robust_radial_angle", radial_needle)
    image = _nonflat_frame()

    auto_result = detector.detect(image, {"detect_method": "auto"})
    radial_result = detector.detect(image, {"detect_method": "radial"})

    assert auto_result["error"] is None
    assert radial_result["error"] is None
    assert auto_needle.call_count == 1
    assert radial_needle.call_count == 1
    # Radial confidence is computed from the sampled image, not a fixed constant.
    assert 0.0 <= radial_result["confidence"] <= 1.0


def test_use_roi_string_boolean_controls_crop(monkeypatch):
    detector, _ = _stub_detector(monkeypatch)
    image = _nonflat_frame()

    disabled = detector.detect(image, {"use_roi": "false"})
    enabled = detector.detect(image, {"use_roi": "true"})

    assert disabled["error"] is None and enabled["error"] is None
    assert disabled["debug_preprocess"].shape == image.shape[:2]
    assert enabled["debug_preprocess"].shape[0] < image.shape[0]
    assert enabled["debug_preprocess"].shape[1] < image.shape[1]


def test_confidence_combines_strategy_scores_and_threshold_boundary(monkeypatch):
    detector, module = _stub_detector(monkeypatch)
    monkeypatch.setattr(module, "find_needle_angle", lambda *a, **k: {
        "angle": 90.0, "radial_confidence": 0.8,
        "line_confidence": 0.6, "strategy_consensus": 0.7,
    })
    image = _nonflat_frame()

    accepted = detector.detect(image, {"min_confidence": 0.7})
    rejected = detector.detect(image, {"min_confidence": 0.701})

    assert accepted["confidence"] == 0.7
    assert accepted["rejected"] is False
    assert rejected["rejected"] is True


def test_clahe_preprocessing_handles_synthetic_exposure_variations():
    """CLAHE should retain useful local contrast under dark/bright exposure shifts."""
    import cv2
    from gauge_reader.preprocess import preprocess

    from test_detector import make_realistic_gauge

    base = make_realistic_gauge(angle_deg=72)
    outputs = []
    for gain, offset in ((0.55, -18), (1.0, 0), (1.35, 20)):
        shifted = cv2.convertScaleAbs(base, alpha=gain, beta=offset)
        outputs.append(preprocess(shifted, clahe=True, denoise=False))

    assert all(output.shape == base.shape for output in outputs)
    # The synthetic exposure changes must not collapse the dial's local edges.
    edge_strength = [
        float(cv2.Canny(cv2.cvtColor(output, cv2.COLOR_BGR2GRAY), 40, 120).sum())
        for output in outputs
    ]
    assert min(edge_strength) > 0
    assert max(edge_strength) / min(edge_strength) < 3.0


def test_center_tracker_reset_clears_previous_frame_state():
    from gauge_reader.temporal import CenterTracker

    tracker = CenterTracker(ema_alpha=0.25)
    tracker.update(100, 200, 50)
    tracker.update(300, 400, 70)
    tracker.reset()

    assert tracker.initialized is False
    assert tracker.get() == (0.0, 0.0, 0.0)
    tracker.update(9, 8, 7)
    assert tracker.get() == (9.0, 8.0, 7.0)
