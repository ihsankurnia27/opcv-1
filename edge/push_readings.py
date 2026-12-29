#!/usr/bin/env python3
"""
Scheduled gauge reading pusher.

Reads config.json, captures from camera, detects needle,
and POSTs result to server API on a configurable interval.
"""

import argparse
import json
import os
import sys
import tempfile
import time
from datetime import datetime, timezone
import urllib.request
import urllib.error
import ssl

import cv2
import numpy as np

# Make gauge_reader importable
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from gauge_reader.detector import GaugeDetector
from gauge_reader.value_filter import ValueFilter

MIN_INTERVAL_SECONDS = 30  # Keep scheduled reads configurable down to 30 seconds.
DEFAULT_INTERVAL_SECONDS = 3600
HEARTBEAT_INTERVAL_SECONDS = 5
DEFAULT_SERVER_URL = "http://192.168.127.143:8082/api/receive_reading.php"


def config_bool(value, default=True):
    if value is None:
        return default
    if isinstance(value, str):
        normalized = value.strip().lower()
        if normalized in {"0", "false", "no", "off", ""}:
            return False
        if normalized in {"1", "true", "yes", "on"}:
            return True
    return bool(value)


def write_status(path, **updates):
    status = {}
    try:
        with open(path, encoding="utf-8") as status_file:
            status.update(json.load(status_file))
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        pass
    status.update(updates)
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=parent, encoding="utf-8", delete=False) as status_file:
        temporary_path = status_file.name
        json.dump(status, status_file)
        status_file.flush()
        os.fsync(status_file.fileno())
    os.replace(temporary_path, path)


def load_config(path="config.json"):
    defaults = {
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
        "interval_seconds": DEFAULT_INTERVAL_SECONDS,
        "server_api_url": DEFAULT_SERVER_URL,
        "api_key": "",
    }
    if os.path.exists(path):
        with open(path) as f:
            defaults.update(json.load(f))
    return defaults


def resolve_interval(config, default=DEFAULT_INTERVAL_SECONDS, on_warning=None):
    """Return a usable interval in seconds; invalid -> default, below min -> min."""
    raw = config.get("interval_seconds", default)
    try:
        requested = int(float(raw))
    except (TypeError, ValueError, OverflowError):
        if on_warning is not None:
            on_warning(f"Invalid interval_seconds; using {default} seconds")
        return default
    if requested < MIN_INTERVAL_SECONDS:
        if on_warning is not None:
            on_warning(f"Interval below {MIN_INTERVAL_SECONDS} seconds; using {MIN_INTERVAL_SECONDS} seconds")
        return MIN_INTERVAL_SECONDS
    return requested


def capture_frame(camera_id=0):
    """Capture from the API-owned camera session when configured.

    A direct OpenCV fallback is retained for standalone --oneshot use, but the
    deployed pusher should use FRAME_API_URL so it never competes for V4L2.
    """
    frame_url = os.environ.get("FRAME_API_URL")
    if frame_url:
        req = urllib.request.Request(frame_url, headers={"Cache-Control": "no-cache"})
        try:
            ca_file = os.environ.get("FRAME_API_CA_FILE")
            context = ssl.create_default_context(cafile=ca_file) if frame_url.startswith("https://") else None
            with urllib.request.urlopen(req, timeout=10, context=context) as resp:
                data = resp.read()
            frame = cv2.imdecode(np.frombuffer(data, dtype="uint8"), cv2.IMREAD_COLOR)
            if frame is None:
                raise RuntimeError("frame API returned invalid JPEG")
            return frame
        except Exception as exc:
            raise RuntimeError(f"frame API unavailable: {exc}") from exc
    cap = cv2.VideoCapture(camera_id, cv2.CAP_V4L2)
    try:
        if not cap.isOpened():
            raise RuntimeError(f"cannot open camera {camera_id}")
        ret, frame = cap.read()
    finally:
        cap.release()
    if not ret:
        raise RuntimeError(f"failed to capture frame from camera {camera_id}")
    return frame


def push_to_server(payload, config):
    url = config.get("server_api_url", DEFAULT_SERVER_URL)
    api_key = config.get("api_key", "")

    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(url, data=data, method="POST")
    req.add_header("Content-Type", "application/json")
    if api_key:
        req.add_header("Authorization", f"Bearer {api_key}")

    last_error = "unknown error"
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                body = resp.read()
                try:
                    result = json.loads(body)
                except (json.JSONDecodeError, UnicodeDecodeError):
                    detail = body.decode("utf-8", errors="replace").strip()[:300]
                    last_error = f"server returned non-JSON response (HTTP {getattr(resp, 'status', 200)}): {detail or '<empty body>'}"
                    # A malformed successful response is a server/application error;
                    # retrying the same reading cannot make it valid.
                    break
                if not isinstance(result, dict):
                    last_error = f"server returned unexpected JSON response: {type(result).__name__}"
                    break
                if result.get("status") == "error":
                    last_error = f"server rejected reading: {result.get('message', 'unspecified error')}"
                    break
                return result, None
        except urllib.error.HTTPError as e:
            detail = e.read().decode(errors='replace')[:300]
            last_error = f"HTTP {e.code}: {detail}"
            # Authentication/validation errors will not improve on retry.
            if e.code in (400, 401, 403, 404, 405, 413, 422):
                break
        except urllib.error.URLError as e:
            last_error = str(e.reason)
        except TimeoutError as e:
            last_error = str(e)
        except Exception as e:
            last_error = str(e)
        if attempt < 2:
            time.sleep(2 ** attempt)
    return None, last_error


def do_reading(config, camera_id=0, value_filter=None, detector=None):
    try:
        frame = capture_frame(camera_id)
    except Exception as e:
        print(f"[{time.strftime('%H:%M:%S')}] Capture error: {e}")
        return {"error": str(e)}

    if detector is None:
        print(f"[{time.strftime('%H:%M:%S')}] Detection error: detector unavailable")
        return {"error": "detector unavailable"}
    try:
        result = detector.detect(frame)
    except Exception as e:
        print(f"[{time.strftime('%H:%M:%S')}] Detection error: {e}")
        return {"error": str(e)}
    if result.get("error"):
        print(f"[{time.strftime('%H:%M:%S')}] Detection error: {result['error']}")
        return {"error": result["error"]}

    raw_value = result["value"]
    filtered = value_filter.add(raw_value) if value_filter is not None else raw_value
    if filtered != raw_value:
        print(f"[{time.strftime('%H:%M:%S')}] Spike rejected: {raw_value}→{filtered:.2f}")

    # Produce annotated image for the push payload
    try:
        finalized = detector.finalize_result(result, frame, 1.0, config)
    except Exception as e:
        print(f"[{time.strftime('%H:%M:%S')}] Result error: {e}")
        return {"error": str(e)}

    payload = {
        "point": config["point"],
        "unit": config.get("unit", ""),
        "min": config.get("min_value", 0),
        "max": config.get("max_value", 100),
        "value": round(filtered, 2),
        "angle": finalized["angle"],
        "annotated_image": finalized["annotated_image"],
    }

    resp, err = push_to_server(payload, config)
    if err:
        print(f"[{time.strftime('%H:%M:%S')}] Push error: {err}")
    else:
        print(f"[{time.strftime('%H:%M:%S')}] Pushed {config['point']} = {payload['value']}  server: {resp.get('status', '?')}")
    return {"error": err, "value": payload["value"] if not err else None}


def run_pusher(
    config_path="config.json",
    status_path="/app/runtime/pusher-status.json",
    camera_override=None,
    oneshot=False,
    max_ticks=None,
    config_loader=None,
    reader=None,
    detector_factory=None,
    value_filter_factory=None,
    clock=None,
    sleep=None,
    now_fn=None,
    status_writer=None,
):
    """Run the scheduled pusher with an injectable clock and reader.

    Config is reloaded on every heartbeat tick (<= 5 s) so interval and
    automatic_reading changes apply without waiting out the old interval.
    Disabling automatic_reading clears the pending deadline; re-enabling
    reads on the next tick. A lowered interval moves the next run to
    last_read_finished + new_interval (immediately if already past).
    """
    config_loader = config_loader or load_config
    reader = reader or do_reading
    detector_factory = detector_factory or GaugeDetector
    value_filter_factory = value_filter_factory or ValueFilter
    clock = clock or time.monotonic
    sleep = sleep or time.sleep
    now_fn = now_fn or (lambda: datetime.now(timezone.utc))
    status_writer = status_writer or write_status

    def timestamp():
        return now_fn().isoformat()

    config = None
    point = None
    interval = None
    value_filter = None
    detector = None
    last_read_finished = None
    ticks = 0

    while True:
        new_config = config_loader(config_path)
        if config is None or new_config != config:
            if point is None or new_config.get("point") != point:
                value_filter = value_filter_factory()
            detector = detector_factory(new_config)
            point = new_config.get("point")
            config = new_config

        resolved = resolve_interval(config, on_warning=print if ticks == 0 else None)
        if interval is not None and resolved != interval:
            print(f"  Next reading in {resolved}s...")
        interval = resolved
        camera_id = int(camera_override if camera_override is not None else config.get("camera_id", 0))

        status_writer(status_path, heartbeat=timestamp())

        enabled = config_bool(config.get("automatic_reading", True))
        if not enabled:
            # No read while disabled; clear the pending deadline so re-enabling
            # takes effect on the next heartbeat tick.
            last_read_finished = None
        else:
            now = clock()
            if last_read_finished is None or now - last_read_finished >= interval:
                attempted_at = timestamp()
                outcome = reader(config, camera_id, value_filter=value_filter, detector=detector)
                status_update = {
                    "last_attempt": attempted_at,
                    "last_error": outcome.get("error") if outcome else "Reading failed",
                }
                if outcome and not outcome.get("error"):
                    status_update.update(
                        last_success=attempted_at,
                        last_value=outcome.get("value"),
                        last_error=None,
                    )
                status_writer(status_path, heartbeat=timestamp(), **status_update)
                last_read_finished = clock()

        ticks += 1
        if oneshot or (max_ticks is not None and ticks >= max_ticks):
            break

        if enabled:
            current = clock()
            reference = last_read_finished if last_read_finished is not None else current
            deadline = reference + interval
            wait = min(HEARTBEAT_INTERVAL_SECONDS, max(0.0, deadline - current))
        else:
            wait = HEARTBEAT_INTERVAL_SECONDS
        sleep(wait)


def main():
    parser = argparse.ArgumentParser(description="Periodic gauge reading pusher")
    parser.add_argument("--config", default="config.json", help="Path to config file")
    parser.add_argument("--oneshot", action="store_true", help="Run once and exit")
    parser.add_argument("--camera", type=int, default=None, help="Camera device ID (overrides config)")
    parser.add_argument("--status", default=os.environ.get("PUSHER_STATUS_PATH", "/app/runtime/pusher-status.json"),
                        help="Path for scheduler heartbeat and upload status")
    args = parser.parse_args()

    config = load_config(args.config)
    camera_id = int(args.camera if args.camera is not None else config.get("camera_id", 0))
    interval = resolve_interval(config)

    print(f"Edge pusher started")
    print(f"  Point:      {config['point']}")
    print(f"  Interval:   {interval}s")
    print(f"  Server URL: {config['server_api_url']}")
    print(f"  Camera:     /dev/video{camera_id}")
    print()

    run_pusher(
        config_path=args.config,
        status_path=args.status,
        camera_override=args.camera,
        oneshot=args.oneshot,
    )


if __name__ == "__main__":
    main()
