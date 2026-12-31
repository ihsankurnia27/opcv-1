"""Regression tests for the guided (tap-to-mark) calibration flow.

Covers the edge UI contract in edge/app/static/index.html, the
/api/learn-calibration endpoint, and the gap learning helper:

  - the Guided calibration button keeps its label through the whole flow
  - the calibration surface (feed) is brought into view when it is off-screen
    (narrow/mobile viewports put the feed below the settings column)
  - Apply marks the config dirty and learns from the raw camera frame in edge
    mode instead of the annotated frame
  - finishing calibration resumes the live stream that was running before
  - learn_gap_params measures the low-variance gap between max and min (not
    the scale sweep) and returns a usable min_gap_deg
"""

import json
import os
import re
import sys
from pathlib import Path

import cv2
import numpy as np
import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from app import api
from gauge_reader.find_needle_radial import learn_gap_params

EDGE_DIR = Path(__file__).parent.parent
INDEX_HTML = EDGE_DIR / "app" / "static" / "index.html"


def _read_index() -> str:
    return INDEX_HTML.read_text(encoding="utf-8")


def _norm(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip()


def _function_body(js: str, name: str) -> str:
    """Extract the body of a top-level JS function by brace counting."""
    match = re.search(r"function\s+" + re.escape(name) + r"\s*\([^)]*\)\s*\{", js)
    assert match, f"function {name}() not found in index.html"
    start = match.end()
    depth = 1
    i = start
    while i < len(js) and depth > 0:
        if js[i] == "{":
            depth += 1
        elif js[i] == "}":
            depth -= 1
        i += 1
    return js[start : i - 1]


def _synthetic_profile(gap_start: int, gap_end: int, gap_value=100.0, scale_value=1000.0):
    """Length-360 variance profile with low variance on gap_start..gap_end-1."""
    profile = np.full(360, scale_value, dtype=np.float32)
    i = gap_start
    while i != gap_end:
        profile[i] = gap_value
        i = (i + 1) % 360
    return profile


def _synthetic_gauge(gap_start: int = 45, gap_end: int = 145):
    """500x500 gauge image with tick marks only over the scale sweep.

    The scale sweep runs clockwise from gap_end to gap_start; the dead zone
    (gap) sits between gap_start and gap_end.
    """
    img = np.full((500, 500, 3), 255, np.uint8)
    cx, cy, rad = 250, 250, 200
    for angle in range(0, 360, 3):
        if gap_start < angle < gap_end:
            continue
        r1, r2 = int(rad * 0.80), int(rad * 0.95)
        x1 = int(cx + r1 * np.cos(np.radians(angle)))
        y1 = int(cy + r1 * np.sin(np.radians(angle)))
        x2 = int(cx + r2 * np.cos(np.radians(angle)))
        y2 = int(cy + r2 * np.sin(np.radians(angle)))
        cv2.line(img, (x1, y1), (x2, y2), (0, 0, 0), 3)
    return img


class TestGuidedCalibrationUiContract:
    def test_button_keeps_guided_calibration_label(self):
        body = _function_body(_read_index(), "manualCalibrate")
        labels = set(re.findall(r"btn\.textContent\s*=\s*'([^']*)'", body))
        assert labels == {"...", "Guided calibration"}, (
            "manualCalibrate() must never revert the button label to 'Manual Cal'"
        )

    def test_feed_is_scrolled_into_view_when_calibration_starts(self):
        body = _norm(_function_body(_read_index(), "manualCalibrate"))
        scroll = "body.scrollIntoView({ behavior: 'smooth', block: 'center' })"
        assert scroll in body, (
            "manualCalibrate() must scroll the calibration feed into view"
        )
        assert body.index("classList.add('cal-mode')") < body.index(scroll)
        assert body.index(scroll) < body.index(
            "toast('[OK] Tap the gauge to mark min angle')"
        )
        assert "window.innerHeight" in body, (
            "The scroll must only happen when the feed is not fully visible"
        )

    def test_apply_marks_unsaved_and_sends_raw_edge_frame(self):
        body = _norm(_function_body(_read_index(), "applyCalibration"))
        assert "markConfigDirty();" in body, (
            "applyCalibration() must mark the config dirty so Save is not missed"
        )
        guard = "if (cameraMode === 'client' && blob) form.append('image', blob, 'frame.jpg');"
        assert guard in body, (
            "Edge mode must not upload the annotated frame; only client mode sends its captured frame"
        )
        assert "form.append('image', calImageBlob, 'frame.jpg');" not in body

    def test_calibration_resumes_previous_live_stream(self):
        html = _read_index()
        manual = _norm(_function_body(html, "manualCalibrate"))
        cancel = _norm(_function_body(html, "cancelCalibration"))
        assert "calResumeStream = streamActive;" in manual, (
            "manualCalibrate() must remember whether the live stream was running"
        )
        assert manual.index("calResumeStream = streamActive;") < manual.index(
            "streamActive = false;"
        )
        assert "const resumeStream = calResumeStream;" in cancel
        assert "if (resumeStream) toggleStream();" in cancel, (
            "Finishing calibration must resume the live stream that was running before it"
        )
    def test_toast_does_not_block_gauge_taps(self):
        html = _read_index()
        match = re.search(r"\.toast\s*\{([^}]*)\}", html)
        assert match, ".toast rule not found in index.html"
        assert "pointer-events: none" in match.group(1), (
            "The fixed bottom toast must not intercept gauge taps while visible"
        )


class TestLearnGapParams:
    def test_measures_gap_between_max_and_min(self):
        profile = _synthetic_profile(gap_start=45, gap_end=145, gap_value=100.0)
        params = learn_gap_params(profile, 145.3, 45.2)
        assert params["variance_ratio"] == pytest.approx(0.1, abs=0.01)
        assert params["min_gap_deg"] == 80

    def test_gap_that_wraps_zero(self):
        profile = _synthetic_profile(gap_start=330, gap_end=30, gap_value=200.0)
        params = learn_gap_params(profile, 30.0, 330.0)
        assert params["variance_ratio"] == pytest.approx(0.2, abs=0.01)
        assert params["min_gap_deg"] == 48

    def test_ratio_is_clamped_to_sane_bounds(self):
        flat = np.full(360, 100.0, dtype=np.float32)
        assert learn_gap_params(flat, 145.0, 45.0)["variance_ratio"] == 0.95
        zero_gap = _synthetic_profile(gap_start=45, gap_end=145, gap_value=0.0)
        assert learn_gap_params(zero_gap, 145.0, 45.0)["variance_ratio"] == 0.05


class TestLearnCalibrationEndpoint:
    def test_learns_from_live_frame_when_no_image_is_sent(self, tmp_path, monkeypatch):
        path = tmp_path / "config.json"
        path.write_text(json.dumps({"camera_id": 1, "point": "PG-TEST"}))
        monkeypatch.setattr(api, "CONFIG_PATH", str(path))
        monkeypatch.setattr(api, "_get_frame", lambda camera_id: _synthetic_gauge())
        with TestClient(api.app) as client:
            resp = client.post("/api/learn-calibration", data={
                "center_x": "250",
                "center_y": "250",
                "radius": "200",
                "min_angle": "145",
                "max_angle": "45",
                "point": "PG-TEST",
            })
        assert resp.status_code == 200, resp.text
        body = resp.json()
        assert body["learned"] is True
        assert body["params"]["min_gap_deg"] == 80
        assert body["params"]["variance_ratio"] == pytest.approx(0.05, abs=0.01)
        saved = json.loads(path.read_text())
        assert saved["learned_cal"]["PG-TEST"]["min_gap_deg"] == 80
        assert saved["learned_cal"]["PG-TEST"]["min_angle"] == 145.0
        assert saved["learned_cal"]["PG-TEST"]["max_angle"] == 45.0
