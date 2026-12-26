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
import time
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
        "interval_seconds": 3600,
        "server_api_url": "http://localhost:8082/api/receive_reading.php",
        "api_key": "changeme",
    }
    if os.path.exists(path):
        with open(path) as f:
            defaults.update(json.load(f))
    # Allow container deployment to provide secrets/endpoints without
    # writing them into config.json.
    defaults["server_api_url"] = os.environ.get("SERVER_API_URL", defaults["server_api_url"])
    defaults["api_key"] = os.environ.get("EDGE_API_KEY", defaults["api_key"])
    return defaults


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
    url = config.get("server_api_url", "http://localhost:8082/api/receive_reading.php")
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
                return json.loads(body), None
        except urllib.error.HTTPError as e:
            detail = e.read().decode(errors='replace')[:200]
            last_error = f"HTTP {e.code}: {detail}"
            # Authentication/validation errors will not improve on retry.
            if e.code in (400, 401, 403, 404, 405, 413, 422):
                break
        except urllib.error.URLError as e:
            last_error = str(e.reason)
        except (TimeoutError, json.JSONDecodeError) as e:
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
        return

    if detector is None:
        print(f"[{time.strftime('%H:%M:%S')}] Detection error: detector unavailable")
        return
    try:
        result = detector.detect(frame)
    except Exception as e:
        print(f"[{time.strftime('%H:%M:%S')}] Detection error: {e}")
        return
    if result.get("error"):
        print(f"[{time.strftime('%H:%M:%S')}] Detection error: {result['error']}")
        return

    raw_value = result["value"]
    filtered = value_filter.add(raw_value) if value_filter is not None else raw_value
    if filtered != raw_value:
        print(f"[{time.strftime('%H:%M:%S')}] Spike rejected: {raw_value}→{filtered:.2f}")

    # Produce annotated image for the push payload
    try:
        finalized = detector.finalize_result(result, frame, 1.0, config)
    except Exception as e:
        print(f"[{time.strftime('%H:%M:%S')}] Result error: {e}")
        return

    payload = {
        "point": config["point"],
        "value": round(filtered, 2),
        "angle": finalized["angle"],
        "annotated_image": finalized["annotated_image"],
    }

    resp, err = push_to_server(payload, config)
    if err:
        print(f"[{time.strftime('%H:%M:%S')}] Push error: {err}")
    else:
        print(f"[{time.strftime('%H:%M:%S')}] Pushed {config['point']} = {payload['value']}  server: {resp.get('status', '?')}")


def main():
    parser = argparse.ArgumentParser(description="Periodic gauge reading pusher")
    parser.add_argument("--config", default="config.json", help="Path to config file")
    parser.add_argument("--oneshot", action="store_true", help="Run once and exit")
    parser.add_argument("--camera", type=int, default=None, help="Camera device ID (overrides config)")
    args = parser.parse_args()

    config = load_config(args.config)
    camera_id = int(args.camera if args.camera is not None else config.get("camera_id", 0))
    try:
        requested_interval = int(float(config.get("interval_seconds", 3600)))
        interval = max(MIN_INTERVAL_SECONDS, requested_interval)
    except (TypeError, ValueError):
        print("Invalid interval_seconds; using 3600 seconds")
        requested_interval = 3600
        interval = 3600
    if interval != requested_interval:
        print(f"Interval below {MIN_INTERVAL_SECONDS} seconds; using {MIN_INTERVAL_SECONDS} seconds")

    print(f"Edge pusher started")
    print(f"  Point:      {config['point']}")
    print(f"  Interval:   {interval}s")
    print(f"  Server URL: {config['server_api_url']}")
    print(f"  Camera:     /dev/video{camera_id}")
    print()

    vf = ValueFilter()
    detector = GaugeDetector(config)
    while True:
        do_reading(config, camera_id, value_filter=vf, detector=detector)
        if args.oneshot:
            break
        # Reload config so changing interval/point in the UI takes effect
        # without restarting the pusher container.
        time.sleep(interval)
        new_config = load_config(args.config)
        try:
            new_interval = max(MIN_INTERVAL_SECONDS, int(float(new_config.get("interval_seconds", interval))))
        except (TypeError, ValueError):
            new_interval = interval
        vf = ValueFilter() if new_config.get("point") != config.get("point") else vf
        if new_config != config:
            detector = GaugeDetector(new_config)
        config = new_config
        camera_id = int(args.camera if args.camera is not None else config.get("camera_id", camera_id))
        interval = new_interval
        print(f"  Next reading in {interval}s...")


if __name__ == "__main__":
    main()
