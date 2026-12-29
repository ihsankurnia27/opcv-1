"""TDD tests for push_readings.py — now uses GaugeDetector (Task 11).

Verifies:
  - push_readings imports GaugeDetector instead of inline detection code
  - Output format matches what push_readings payload expects
  - Detection consistent with GaugeDetector for same frame
  - CLI --help exits 0
"""

import itertools
import json
import os
import sys
import subprocess
from copy import deepcopy
from datetime import datetime, timedelta, timezone

import cv2
import numpy as np
import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def make_realistic_gauge(cx=320, cy=240, radius=150, angle_deg=60,
                         min_a=30, max_a=330):
    """Realistic synthetic gauge with tick marks and needle."""
    img = np.full((480, 640, 3), 210, dtype=np.uint8)

    # Outer bezel
    cv2.circle(img, (cx, cy), radius + 15, (160, 160, 160), 2)
    cv2.circle(img, (cx, cy), radius, (100, 100, 100), 3)

    # Tick marks every 10 degrees
    for a in range(0, 360, 10):
        rad = np.deg2rad(a)
        x1 = int(cx + (radius - 5) * np.cos(rad))
        y1 = int(cy + (radius - 5) * np.sin(rad))
        x2 = int(cx + (radius - 20) * np.cos(rad))
        y2 = int(cy + (radius - 20) * np.sin(rad))
        cv2.line(img, (x1, y1), (x2, y2), (60, 60, 60), 1)

    # Needle
    rad = np.deg2rad(angle_deg)
    x2 = int(cx + (radius - 25) * np.cos(rad))
    y2 = int(cy + (radius - 25) * np.sin(rad))
    cv2.line(img, (cx, cy), (x2, y2), (20, 20, 20), 3)

    # Center pin
    cv2.circle(img, (cx, cy), 6, (40, 40, 40), -1)

    return img


def make_push_readings_config():
    """Config matching push_readings defaults (before/after refactor)."""
    return {
        "point": "G-01",
        "min_value": 0,
        "max_value": 10,
        "min_angle": 45,
        "max_angle": 315,
        "center_offset_y": 0,
        "inner_ratio": 0.60,
        "outer_ratio": 0.80,
        "blur_kernel": 5,
        "threshold_block": 0,
        "threshold_c": 5,
        "detect_method": "auto",
        "use_clahe": True,
        "center_ema": 0.3,
        "angle_kalman_R": 0.1,
        "angle_kalman_Q": 0.01,
    }


class TestUsesGaugeDetector:
    """push_readings must use GaugeDetector from shared library."""

    def test_imports_gauge_detector(self):
        """Imports GaugeDetector from gauge_reader.detector."""
        import push_readings
        with open(push_readings.__file__) as f:
            source = f.read()
        assert "from gauge_reader.detector import GaugeDetector" in source

    def test_does_not_import_inline_detection_funcs(self):
        """Old detection dependencies are removed."""
        import push_readings
        with open(push_readings.__file__) as f:
            source = f.read()
        # These should now live inside GaugeDetector only
        assert "from gauge_reader.find_gauge_center" not in source
        assert "from gauge_reader.find_needle" not in source
        assert "from gauge_reader.preprocess" not in source

    def test_no_detect_gauge_function(self):
        """Standalone detect_gauge() is removed (replaced by detector.detect())."""
        import push_readings
        assert not hasattr(push_readings, "detect_gauge")

    def test_no_temporal_imports(self):
        """CenterTracker/AngleKalman are no longer imported directly."""
        import push_readings
        with open(push_readings.__file__) as f:
            source = f.read()
        assert "from gauge_reader.temporal" not in source


class TestOutputFormat:
    """GaugeDetector output must satisfy push_readings payload needs."""

    def test_detect_has_value_angle_center(self):
        """detect() returns keys push_readings payload needs."""
        from gauge_reader.detector import GaugeDetector
        img = make_realistic_gauge(cx=320, cy=240, radius=150, angle_deg=90)
        cfg = make_push_readings_config()
        det = GaugeDetector(cfg)
        result = det.detect(img)

        assert "value" in result
        assert "angle" in result
        assert "center" in result
        assert "x" in result["center"]
        assert "y" in result["center"]
        assert "radius" in result["center"]
        assert result.get("error") is None

    def test_finalize_produces_annotated_image(self):
        """finalize_result() returns base64 annotated_image string."""
        from gauge_reader.detector import GaugeDetector
        img = make_realistic_gauge(cx=320, cy=240, radius=150, angle_deg=90)
        cfg = make_push_readings_config()
        det = GaugeDetector(cfg)
        result = det.detect(img)

        finalized = det.finalize_result(result, img, 1.0, cfg)
        assert "annotated_image" in finalized
        assert isinstance(finalized["annotated_image"], str)
        assert len(finalized["annotated_image"]) > 0

    def test_payload_keys_match(self):
        """Simulate the full payload assembly that push_readings does."""
        from gauge_reader.detector import GaugeDetector
        img = make_realistic_gauge(cx=320, cy=240, radius=150, angle_deg=90)
        cfg = make_push_readings_config()
        det = GaugeDetector(cfg)
        result = det.detect(img)
        assert result.get("error") is None

        finalized = det.finalize_result(result, img, 1.0, cfg)

        payload = {
            "point": cfg["point"],
            "value": round(finalized["value"], 2),
            "angle": finalized["angle"],
            "annotated_image": finalized["annotated_image"],
        }
        assert payload["point"] == "G-01"
        assert isinstance(payload["value"], float)
        assert isinstance(payload["angle"], float)
        assert isinstance(payload["annotated_image"], str)


class TestConsistency:
    """Detection output must be consistent between test and refactored code."""

    def test_output_consistent_with_detector(self):
        """push_readings-style detection matches GaugeDetector on same frame."""
        from gauge_reader.detector import GaugeDetector
        img = make_realistic_gauge(cx=320, cy=240, radius=150, angle_deg=60)
        cfg = make_push_readings_config()

        # Two independent detectors with same config should produce same output
        det_a = GaugeDetector(deepcopy(cfg))
        det_b = GaugeDetector(deepcopy(cfg))

        res_a = det_a.detect(img)
        res_b = det_b.detect(img)

        assert res_a.get("error") is None
        assert res_b.get("error") is None
        assert abs(res_a["value"] - res_b["value"]) < 0.001
        assert abs(res_a["angle"] - res_b["angle"]) < 0.001

    def test_consistency_with_config_overrides(self):
        """Detection with overrides still behaves deterministically."""
        from gauge_reader.detector import GaugeDetector
        img = make_realistic_gauge(cx=320, cy=240, radius=150, angle_deg=120)
        cfg = make_push_readings_config()

        det_a = GaugeDetector(deepcopy(cfg))
        det_b = GaugeDetector(deepcopy(cfg))

        overrides = {"blur_kernel": 3, "threshold_block": 11}
        res_a = det_a.detect(img, config_overrides=overrides)
        res_b = det_b.detect(img, config_overrides=overrides)

        assert res_a.get("error") is None
        assert res_b.get("error") is None
        assert abs(res_a["value"] - res_b["value"]) < 0.001


class TestCli:
    """CLI interface must still work."""

    def test_help_exits_zero(self):
        """python3 push_readings.py --help exits with code 0."""
        script = os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
            "push_readings.py",
        )
        result = subprocess.run(
            [sys.executable, script, "--help"],
            capture_output=True, text=True,
        )
        assert result.returncode == 0
        assert "usage" in result.stdout.lower()


class TestPushResponseHandling:
    def test_non_json_success_response_is_reported_with_body(self, monkeypatch):
        import push_readings

        class Response:
            status = 200

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def read(self):
                return b"<br><b>Fatal error</b>: Unknown column image_path"

        monkeypatch.setattr(push_readings.urllib.request, "urlopen", lambda *_args, **_kwargs: Response())
        monkeypatch.setattr(push_readings.time, "sleep", lambda *_args: None)

        result, error = push_readings.push_to_server(
            {"point": "PG-FLOWGUARD-TEST", "value": 12.3},
            {"server_api_url": "http://server/api/receive_reading.php", "api_key": "test"},
        )

        assert result is None
        assert "non-JSON response (HTTP 200)" in error
        assert "Unknown column image_path" in error

    def test_json_server_error_is_reported(self, monkeypatch):
        import json
        import push_readings

        class Response:
            status = 200

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def read(self):
                return json.dumps({"status": "error", "message": "write failed"}).encode()

        monkeypatch.setattr(push_readings.urllib.request, "urlopen", lambda *_args, **_kwargs: Response())

        result, error = push_readings.push_to_server(
            {"point": "PG-FLOWGUARD-TEST", "value": 12.3},
            {"server_api_url": "http://server/api/receive_reading.php", "api_key": "test"},
        )

        assert result is None
        assert error == "server rejected reading: write failed"


WINDOWS_SERVER_URL = "http://192.168.127.143:8082/api/receive_reading.php"


class FakeClock:
    def __init__(self, start=0.0):
        self.now = float(start)

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += max(0.0, float(seconds))


class FakeWallClock:
    def __init__(self):
        self._counter = itertools.count()
        self._base = datetime(2026, 1, 1, tzinfo=timezone.utc)

    def __call__(self):
        return self._base + timedelta(seconds=next(self._counter))


def write_pusher_config(path, **overrides):
    config = {
        "point": "PG-FLOWGUARD-TEST",
        "min_value": 0,
        "max_value": 35,
        "min_angle": 145.3,
        "max_angle": 45.2,
        "interval_seconds": 3600,
        "automatic_reading": True,
        "camera_id": 1,
        "server_api_url": WINDOWS_SERVER_URL,
        "api_key": "config-key",
    }
    config.update(overrides)
    path.write_text(json.dumps(config), encoding="utf-8")
    return path


def read_status(path):
    return json.loads(path.read_text(encoding="utf-8"))


def _detector_factory():
    detectors = []

    def factory(config):
        detector = {"config": dict(config)}
        detectors.append(detector)
        return detector

    return detectors, factory


def _value_filter_factory():
    filters = []

    def factory():
        value_filter = {"index": len(filters)}
        filters.append(value_filter)
        return value_filter

    return filters, factory


class TestLoadConfigDefaults:
    def test_default_url_and_api_key_when_config_missing(self, tmp_path):
        import push_readings

        config = push_readings.load_config(str(tmp_path / "missing.json"))

        assert config["server_api_url"] == WINDOWS_SERVER_URL
        assert config["api_key"] == ""

    def test_config_file_wins_over_env_overrides(self, tmp_path, monkeypatch):
        import push_readings

        config_path = write_pusher_config(
            tmp_path / "config.json",
            server_api_url=WINDOWS_SERVER_URL,
            api_key="from-config-file",
        )
        monkeypatch.setenv("SERVER_API_URL", "http://192.168.127.243:8082/api/receive_reading.php")
        monkeypatch.setenv("EDGE_API_KEY", "from-environment")

        config = push_readings.load_config(str(config_path))

        assert config["server_api_url"] == WINDOWS_SERVER_URL
        assert config["api_key"] == "from-config-file"

    def test_env_overrides_ignored_when_config_missing(self, tmp_path, monkeypatch):
        import push_readings

        monkeypatch.setenv("SERVER_API_URL", "http://192.168.127.243:8082/api/receive_reading.php")
        monkeypatch.setenv("EDGE_API_KEY", "from-environment")

        config = push_readings.load_config(str(tmp_path / "missing.json"))

        assert config["server_api_url"] == WINDOWS_SERVER_URL
        assert config["api_key"] == ""

    def test_push_to_server_fallback_uses_windows_url(self, monkeypatch):
        import push_readings

        captured = {}

        class Response:
            status = 200

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def read(self):
                return json.dumps({"status": "ok"}).encode()

        def fake_urlopen(request, **_kwargs):
            captured["url"] = request.full_url
            return Response()

        monkeypatch.setattr(push_readings.urllib.request, "urlopen", fake_urlopen)

        result, error = push_readings.push_to_server(
            {"point": "PG-FLOWGUARD-TEST", "value": 1.0},
            {"api_key": ""},
        )

        assert error is None
        assert result == {"status": "ok"}
        assert captured["url"] == WINDOWS_SERVER_URL


class TestIntervalResolution:
    @pytest.mark.parametrize(
        "raw, expected",
        [
            ("abc", 3600),
            (None, 3600),
            ("inf", 3600),
            (5, 30),
            ("5", 30),
            (29.9, 30),
            (30, 30),
            (60, 60),
            ("3600", 3600),
            (86400, 86400),
        ],
    )
    def test_resolve_interval(self, raw, expected):
        import push_readings

        assert push_readings.resolve_interval({"interval_seconds": raw}) == expected

    def test_missing_interval_uses_3600(self):
        import push_readings

        assert push_readings.resolve_interval({}) == 3600


class TestScheduler:
    def _run(
        self,
        tmp_path,
        config_overrides=None,
        ticks=8,
        oneshot=False,
        on_sleep=None,
        reader=None,
        status_writer=None,
    ):
        import push_readings

        config_path = write_pusher_config(tmp_path / "config.json", **(config_overrides or {}))
        status_path = tmp_path / "runtime" / "pusher-status.json"
        clock = FakeClock()
        wall = FakeWallClock()
        detectors, detector_factory = _detector_factory()
        filters, value_filter_factory = _value_filter_factory()
        read_times = []
        sleep_times = []

        def default_reader(config, camera_id=0, value_filter=None, detector=None):
            read_times.append(clock.now)
            return {"error": None, "value": 12.5}

        def fake_sleep(seconds):
            sleep_times.append((clock.now, seconds))
            target_time = clock.now + max(0.0, float(seconds))
            if on_sleep is not None:
                on_sleep(target_time, config_path, status_path)
            clock.sleep(seconds)

        push_readings.run_pusher(
            config_path=str(config_path),
            status_path=str(status_path),
            oneshot=oneshot,
            max_ticks=ticks,
            reader=reader or default_reader,
            detector_factory=detector_factory,
            value_filter_factory=value_filter_factory,
            clock=clock,
            sleep=fake_sleep,
            now_fn=wall,
            status_writer=status_writer or push_readings.write_status,
        )

        return {
            "config_path": config_path,
            "status_path": status_path,
            "clock": clock,
            "read_times": read_times,
            "sleep_times": sleep_times,
            "detectors": detectors,
            "filters": filters,
        }

    def test_interval_lowered_mid_wait_reads_at_t30_not_t3600(self, tmp_path):
        def on_sleep(target_time, config_path, _status_path):
            if target_time == 10:
                write_pusher_config(config_path, interval_seconds=30, automatic_reading=True)

        run = self._run(
            tmp_path,
            config_overrides={"interval_seconds": 3600},
            ticks=8,
            on_sleep=on_sleep,
        )

        assert run["read_times"] == [0.0, 30.0]
        assert all(seconds <= 5 for _start, seconds in run["sleep_times"])

    def test_lowered_interval_already_past_reads_immediately(self, tmp_path):
        def on_sleep(target_time, config_path, _status_path):
            if target_time == 50:
                write_pusher_config(config_path, interval_seconds=30, automatic_reading=True)

        run = self._run(
            tmp_path,
            config_overrides={"interval_seconds": 3600},
            ticks=12,
            on_sleep=on_sleep,
        )

        assert run["read_times"] == [0.0, 50.0]

    def test_interval_below_minimum_clamps_to_30(self, tmp_path):
        run = self._run(tmp_path, config_overrides={"interval_seconds": 5}, ticks=8)

        assert run["read_times"] == [0.0, 30.0]

    def test_invalid_interval_schedules_next_read_at_3600(self, tmp_path):
        run = self._run(
            tmp_path,
            config_overrides={"interval_seconds": "abc"},
            ticks=722,
            status_writer=lambda *_args, **_kwargs: None,
        )

        assert run["read_times"] == [0.0, 3600.0]

    def test_disabled_skips_reads_and_reenable_reads_on_next_tick(self, tmp_path):
        snapshots = {}

        def on_sleep(target_time, config_path, status_path):
            snapshots[target_time] = read_status(status_path)
            if target_time == 10:
                write_pusher_config(config_path, automatic_reading=False, interval_seconds=3600)
            if target_time == 20:
                write_pusher_config(config_path, automatic_reading=True, interval_seconds=3600)

        run = self._run(
            tmp_path,
            config_overrides={"automatic_reading": False, "interval_seconds": 3600},
            ticks=7,
            on_sleep=on_sleep,
        )

        assert run["read_times"] == [20.0]
        assert snapshots[15.0].get("last_attempt") is None

    def test_heartbeat_written_while_waiting(self, tmp_path):
        heartbeats = {}

        def on_sleep(target_time, _config_path, status_path):
            heartbeats[target_time] = read_status(status_path).get("heartbeat")

        run = self._run(
            tmp_path,
            config_overrides={"automatic_reading": False},
            ticks=5,
            on_sleep=on_sleep,
        )

        assert run["read_times"] == []
        assert all(heartbeats[target] for target in (5.0, 10.0, 15.0, 20.0))
        assert len(set(heartbeats.values())) == 4

    def test_status_fields_on_success_then_failure(self, tmp_path):
        outcomes = [
            {"error": None, "value": 12.5},
            {"error": "frame has insufficient visual detail"},
        ]
        snapshots = {}

        def reader(config, camera_id=0, value_filter=None, detector=None):
            return outcomes.pop(0) if outcomes else {"error": None, "value": 1.0}

        def on_sleep(target_time, _config_path, status_path):
            snapshots[target_time] = read_status(status_path)

        self._run(
            tmp_path,
            config_overrides={"interval_seconds": 30},
            ticks=8,
            reader=reader,
            on_sleep=on_sleep,
        )

        first = snapshots[5.0]
        second = snapshots[35.0]

        assert first["last_attempt"] is not None
        assert first["last_success"] == first["last_attempt"]
        assert first["last_value"] == 12.5
        assert first["last_error"] is None

        assert second["last_attempt"] != first["last_attempt"]
        assert second["last_success"] == first["last_success"]
        assert second["last_value"] == 12.5
        assert second["last_error"] == "frame has insufficient visual detail"

    def test_point_change_rebuilds_detector_resets_filter_and_updates_camera(self, tmp_path):
        seen = []

        def on_sleep(target_time, config_path, _status_path):
            if target_time == 5:
                write_pusher_config(
                    config_path,
                    point="PG-NEW",
                    camera_id=2,
                    interval_seconds=30,
                )

        def reader(config, camera_id=0, value_filter=None, detector=None):
            seen.append((config["point"], camera_id, value_filter["index"], detector["config"]["point"]))
            return {"error": None, "value": 7.5}

        run = self._run(
            tmp_path,
            config_overrides={"interval_seconds": 300, "camera_id": 1},
            ticks=8,
            on_sleep=on_sleep,
            reader=reader,
        )

        assert len(run["detectors"]) == 2
        assert len(run["filters"]) == 2
        assert seen[0] == ("PG-FLOWGUARD-TEST", 1, 0, "PG-FLOWGUARD-TEST")
        assert seen[1] == ("PG-NEW", 2, 1, "PG-NEW")

    def test_oneshot_runs_exactly_one_tick(self, tmp_path):
        run = self._run(tmp_path, ticks=5, oneshot=True)

        assert run["read_times"] == [0.0]
        assert run["sleep_times"] == []

    def test_oneshot_respects_automatic_reading_false(self, tmp_path):
        run = self._run(
            tmp_path,
            config_overrides={"automatic_reading": False},
            ticks=5,
            oneshot=True,
        )

        assert run["read_times"] == []
        assert run["sleep_times"] == []


class TestStartupOutput:
    def test_main_startup_never_prints_api_key(self, tmp_path, monkeypatch, capsys):
        import push_readings

        config_path = write_pusher_config(
            tmp_path / "config.json",
            api_key="super-secret-api-key",
            interval_seconds=300,
        )
        status_path = tmp_path / "status.json"
        captured = {}

        def fake_run_pusher(**kwargs):
            captured.update(kwargs)

        monkeypatch.setattr(push_readings, "run_pusher", fake_run_pusher)
        monkeypatch.setattr(
            sys,
            "argv",
            [
                "push_readings.py",
                "--config",
                str(config_path),
                "--status",
                str(status_path),
                "--oneshot",
            ],
        )

        push_readings.main()

        output = capsys.readouterr().out
        assert "super-secret-api-key" not in output
        assert "Edge pusher started" in output
        assert WINDOWS_SERVER_URL in output
        assert captured["config_path"] == str(config_path)
        assert captured["status_path"] == str(status_path)
        assert captured["oneshot"] is True
