# Edge — Gauge Detection Device

Runs on Orange Pi (or any Linux device with camera). FastAPI + OpenCV detects analog gauge needle position, pushes readings to the native Windows app server.

## Services

| Container | Port | Role |
|-----------|------|------|
| `uvls-edge` | `:8765` HTTPS | FastAPI gauge detection API + web UI |
| `uvls-edge-pusher` | — | Scheduled capture + upload (`push_readings.py`) |
| `uvls-edge-redirect` | `:80` HTTP | Redirects `http://` → `https://:8765` |

## Quick Start

```bash
# First time: create shared network
docker network create uvls-net

# Create writable config directory; migrate existing calibration if present.
install -d -m 700 runtime
if [ -f config.json ]; then
  install -m 600 config.json runtime/config.json
else
  install -m 600 config.json.example runtime/config.json
fi
# Edit runtime/config.json (or use the edge web UI) to set the point, calibration,
# and upload settings (server_api_url, api_key, interval_seconds, automatic_reading).

# Start
docker compose up -d --build
```

`edge/runtime/config.json` is the single source of truth for the edge upload settings; the API
updates it atomically (temp file + fsync + `os.replace`) through `POST /api/config`. The scheduler
reads the same directory and requests JPEGs from the API, so it does not open the camera. It
starts with the normal Compose stack.

### Current gauge prototype deployment

The current prototype uses these runtime settings on the Orange Pi:

| Setting | Value |
|---------|-------|
| Server receive endpoint | `http://192.168.127.143:8082/api/receive_reading.php` |
| Test point | `PG-FLOWGUARD-TEST` |
| Test range / unit | `0–35 psi` |
| Shipped example/live interval | `300` seconds (5 minutes) |
| Interval slider range | `30`–`86400` seconds, step `30` |
| Minimum interval enforced by the pusher | `30` seconds |
| Code fallback interval | `3600` seconds (when missing or invalid) |
| Container restart policy | `unless-stopped` |

The `0–35 psi` mapping is a prototype estimate, **not a calibrated
instrument measurement**. Keep the readings on `PG-FLOWGUARD-TEST`; do not
substitute an operating point such as `LT-1101` until the gauge is calibrated
and the point mapping is explicitly approved. The live calibration and point
settings belong in the ignored `runtime/config.json`, not in this example file.

### Scheduled pusher behavior

The pusher uses the Orange Pi and the Windows app server as the only upload target
(`http://192.168.127.143:8082/api/receive_reading.php` by default). It reloads
`runtime/config.json` on every heartbeat tick (at most 5 seconds between ticks), writes a heartbeat
each tick, and reads immediately when automatic readings are enabled or when the configured
interval has elapsed. Changes to `interval_seconds` or `automatic_reading` in the UI therefore take
effect within one heartbeat tick instead of waiting out the previous interval. A disabled toggle
stops scheduled reads and clears the pending deadline; re-enabling reads on the next tick. An
invalid interval falls back to `3600` seconds and a value below `30` is clamped to `30`.

It requests a frame from the API-owned camera session, runs gauge detection and value filtering,
and POSTs the value, angle, and annotated image to the server. A failed upload is retried up to
three times with short backoff (authentication and validation errors are not retried); if the cycle
still fails, it logs an error and tries again on the next scheduled cycle.

Check the pusher and its status with:

```bash
docker ps --filter name=uvls-edge-pusher
docker logs --tail 100 uvls-edge-pusher
docker inspect --format '{{.HostConfig.RestartPolicy.Name}} {{.State.Status}}' uvls-edge-pusher
curl -sk https://192.168.127.227:8765/api/pusher-status
```

`GET /api/pusher-status` returns the status file fields plus computed flags:
`heartbeat`, `last_attempt`, `last_success`, `last_value`, `last_error`, `running` (true while the
last heartbeat is younger than 20 seconds) and `enabled` (the current `automatic_reading` value).
The status file defaults to `/app/runtime/pusher-status.json` and can be overridden with the
`PUSHER_STATUS_PATH` environment variable.

`unless-stopped` restarts the pusher after a crash or host reboot, but a manual
`docker compose stop pusher` leaves it stopped until it is explicitly started
again. Start it with `docker compose up -d pusher`.

The server upserts the latest value for a point/date/shift. Thus a five-minute
interval does **not** create a separate historical row for every sample; the
shift cell is updated with the latest successful reading. Automatic readings
include an `Edge gauge auto` remark; the current Alert view may also surface
that remark, so verify the reading in the logsheet and treat Alert entries
accordingly until that view is adjusted.

## Network

The current deployment uses the LAN `192.168.127.0/24`: Orange Pi edge
`192.168.127.227` and native Windows app server `192.168.127.143:8082`
(host `DESKTOP-FGJLA08`, bundle root `C:\opcv server\uvls-windows-1.0.0`).
Use only these current LAN addresses for deployment and health checks.

## HTTP→HTTPS Redirect

Access `http://<edge-ip>` (port 80) auto-redirects to `https://<edge-ip>:8765`.  
The redirect container is `nginx:alpine`, no config needed beyond default.conf.

## Git Setup

```bash
# Clone on edge device
git clone https://github.com/ihsankurnia27/opcv-1.git /root/opcv-1
ln -s /root/opcv-1/edge /root/edge
cd /root/edge
# Follow Quick Start to initialize runtime/config.json.
```

`config.json` and `runtime/config.json` are gitignored — secrets never committed.

**Camera**: USB camera on Orange Pi is `/dev/video1` (video0 = SoC hw encoder). Set `"camera_id": 1` in runtime/config.json. Adjust the Compose device list if the camera is enumerated differently.

## Auto-Update (cron)

```bash
crontab -e

# Add: every 10 min, check for updates and rebuild
*/10 * * * * cd /root/opcv-1 && git pull >> /var/log/edge-update.log 2>&1 && cd /root/edge && docker compose up -d --build >> /var/log/edge-update.log 2>&1
```

## Gauge Detection Pipeline

1. Center detection (`find_gauge_center`): blob detector → HoughCircles fallback
2. Frame resized to **480px** internally (`_DETECT_USE_W`) for ~2× faster CV ops
3. Coords upscaled back to original resolution after detection
4. Optional Gaussian blur + adaptive threshold
5. Radial sampling — pixel intensity along 360 rays at configurable `inner_ratio`/`outer_ratio`
6. Darkest ray = needle position, parabola fit for sub-degree precision
7. `angle_to_value()` — shared linear interpolation with wrap-around → value

## Smoothing

`ValueFilter` (median window + EMA + spike rejection) runs in both:
- **Stream detect loop** — `api.py` reader thread, filter re-initialized on config changes
- **Scheduled pusher** — `push_readings.py`

Config keys: `filter_alpha` (EMA rate, default 0.15), `filter_max_jump` (spike threshold, default 1.5), `filter_window` (median window size, default 5). Web UI has smoothing controls in config panel. Spike rejection allows up to 5 consecutive jumps before accepting.

## Web UI

Material Design 3 theme with a teal/cyan palette (`--md-primary: #006874`, `--md-primary-container: #97f0ff`, `--md-surface: #f5fafb`) and Roboto / Roboto Mono typography. The page is one HTML file (`app/static/index.html`) built from pill buttons, filled cards, outlined fields, compact accordions, feed tabs and a HUD overlay. Features:
- Live MJPEG feed with detection HUD overlay (value, angle, center, confidence, status)
- **Debug stream modes:** Annotated, Raw, Preprocessed (grayscale), Preprocessed + Ann, Binary (BW), Binary + Ann
- Edge Cam (device stream) and Client Cam (getUserMedia) modes
- Auto-calibrate (variance gap detection) and Guided calibration (tap-to-mark on the one-shot frame)
- One-shot capture, continuous detect mode
- Config save/load, camera enumeration, points list from server
- Version display; deploy updates from the host with Docker Compose

### Layout

- **Desktop (>= 961px):** two panes. The camera sits on the left (3/5 of the width, `minmax(0, 3fr)`) and the settings on the right (2/5, `minmax(360px, 2fr)`). The camera pane is sticky (`top: 104px`, `max-height: calc(100vh - 116px)`) so the gauge stays visible while the settings pane scrolls. The workspace is capped at `1920px` and centered.
- **Mobile and tablet (< 961px):** single column. Settings come first, then the feed. No desktop auto-start; the operator presses Start.

Basic Settings contains, in this order: Camera, Camera Controls (V4L2), Monitoring point, Gauge range, Automatic readings.

- **Camera:** device select, Scan, resolution, native-resolution label.
- **Camera Controls (V4L2):** brightness, contrast, gain, requested auto exposure, exposure absolute (label `Exposure (100 µs)`), a Leave unchanged button per control, actual driver readbacks, Refresh, Apply and Reset. Leave unchanged (`-1`) skips writing that control; it does not restore the driver default.
- **Monitoring point, Gauge range, Automatic readings:** point select, min/max value, unit, Guided calibration, enable scheduled uploads, interval presets (1 min, 5 min, 10 min, 30 min, Custom) and Save & Start.
- **Advanced settings** (closed by default): Connection, Calibration, Circle Tuning, Detection, Presets, Smoothing v2, Smoothing, Detection Pipeline, Tuning Guide. Camera Controls is not in Advanced settings.

### Guided calibration

- The **Guided calibration** button sits in the Gauge range card. It pauses the live stream, takes a one-shot frame and shows it for tapping.
- The feed scrolls into view automatically when it is not fully visible (narrow/mobile viewports place the feed below the settings), and tapping the gauge marks the MIN angle start, then the MAX angle end.
- **Apply** writes the marked angles into the Min angle / Max angle inputs, marks the configuration as unsaved (`Unsaved changes`), and calls `POST /api/learn-calibration`. In Edge Cam mode the server learns from the raw live camera frame; in Client Cam mode the captured frame is uploaded. Press Save to persist the angles.
- **Cancel** discards the marks. Both Apply and Cancel resume the live stream if it was running before calibration started.

### Edge Cam auto-start

- On desktop (`min-width: 961px`) only, after config load and camera enumeration finish, the Edge Cam stream starts automatically when the Edge Cam tab is active and no stream is running.
- Resizing into the desktop breakpoint (`matchMedia('(min-width: 961px)')` change listener) also triggers auto-start when allowed. Leaving desktop does not stop an active stream.
- Manual Stop suppresses auto-start for the rest of the page session. Manual Start clears the suppression and is the retry path after an error.
- A failed start (request error, or no first frame within 12 seconds, `STREAM_START_TIMEOUT_MS = 12000`) is never retried automatically. Press Start to retry.
- Auto-start never runs below 961px. Client Cam never prompts for camera permission on page load.

### Stream placeholder and error states

`#feed-placeholder` carries `data-state` (`idle`, `loading`, `error`; hidden when `live`) and shows:

| State | Title | Subtitle |
|-------|-------|----------|
| Idle (Edge Cam) | `No Camera Feed` | `Select source and press Start` |
| Loading | `Connecting to Edge camera…` | `Waiting for the first frame` |
| Error (request failed) | `Edge camera unavailable` | `Check the camera and press Start to retry` |
| Error (12 s timeout) | `Edge camera unavailable` | `No frame received - press Start to retry` |
| Idle (Client Cam) | `Client Camera` | `Press Start to allow camera access` |

When the first frame arrives the placeholder is hidden and the title `Edge camera live` is announced.

### Accessibility

- A permanent, visually hidden live region (`#feed-live-status`, `role="status"`, `aria-live="polite"`, class `.sr-only`) announces stream state changes: `No Camera Feed`, `Connecting to Edge camera…`, `Edge camera live`, `Edge camera unavailable`. `#feed-placeholder` itself has no `role` or `aria-live`.
- Visible keyboard focus: `outline: 2px solid var(--md-primary); outline-offset: 2px` on buttons, `.btn`, `.feed-tab`, `input`, `input[type="range"]`, `select`, and `summary`.
- Contrast: placeholder text uses full `var(--md-on-surface-variant)` (#3f4849) on `#e8f4f6` (about 8.1:1, WCAG AA). The error title uses `var(--md-error)` through the scoped selector `.feed-placeholder[data-state="error"] #feed-placeholder-title`.
- Reduced motion: `@media (prefers-reduced-motion: reduce)` disables transitions and animations.
- Static contract tests: `edge/tests/test_edge_ui_layout.py` pins the desktop two-pane grid, mobile fallback, Basic camera controls placement, focus-visible styles, placeholder contrast, reduced motion, auto-start sequencing, manual-stop suppression, placeholder copy/ids, live region, failed-start flag, and the breakpoint listener.

## Detection Fine-Tuning Guide

The web UI includes 6 stream modes for debugging. Toggle them to see exactly what the algorithm sees at each stage. Detection runs at **480px** internally (`_DETECT_USE_W`), then coords are upscaled to original resolution.

### 1. Fix Flickering Binary (Lighting Instability)

Switch to **Binary (BW)** — if the white needle edges flicker/pulse, the threshold is too sensitive.

| Parameter | Try | Effect |
|-----------|-----|--------|
| `Threshold Block` | 11, 15, 21 | Higher = larger regions, ignores small lighting variations |
| `Threshold C` | 7, 9, 12 | Higher = more aggressive binarization, washes out weaker edges |

Rule: bump `threshold_block` first. Only touch `threshold_c` if edges still noisy.

### 2. Fix Needle Angle Jitter (Edge Noise)

Switch to **Binary + Ann** — if the binary image looks stable but the green needle line jumps between two positions, Hough line detection is seeing competing edges in the annulus.

| Parameter | Try | Effect |
|-----------|-----|--------|
| `Blur Kernel` | 7, 9, 11 | Smoothens grayscale before threshold, fewer spurious edges |
| `detect_method` | `radial` | Fallback to darkest-ray method — less precise but stable |

Don't exceed `Blur Kernel` 11 or the actual needle edge will blur away.

### 3. Smooth Residual Jitter

If binary and detection look mostly correct but the reported value still bounces, tighten the temporal filters.

| Parameter | Try | Effect |
|-----------|-----|--------|
| `Angle Kalman R` (measurement noise) | 0.3, 0.5 | Higher = filter trusts measurement less, smooths more |
| `Angle Kalman Q` (process noise) | 0.005, 0.001 | Lower = filter assumes needle moves slowly |
| `Filter Alpha` (EMA) | 0.10, 0.08 | Lower = more smoothing, more lag |

Start with Kalman (`R`/`Q`) before reducing EMA alpha — Kalman adapts to movement speed better.

### 4. Fix Center Jitter

If the gauge circle jumps around frame to frame (noticed in Raw or Preprocessed + Ann):

| Parameter | Try | Effect |
|-----------|-----|--------|
| `Center EMA` | 0.20, 0.15 | Lower = smoother center tracking, but more lag on fast changes |

### Quick Workflow

1. Select **Binary + Ann** in the view dropdown
2. Check if binary edges are crisp and stable
3. If flickering → increase `Threshold Block` / `Threshold C`
4. If binary stable but green needle doesn't match the real gauge needle → increase `Blur Kernel`
5. If everything looks right but value still bounces → increase `Angle Kalman R`, decrease `Angle Kalman Q`
6. Tweak one parameter at a time, watch the HUD live

## Files

```
edge/
├── Dockerfile.edge       # Python 3.12 + OpenCV
├── docker-compose.yml    # api + pusher + redirect services
├── config.json.example   # Template (no secrets)
├── runtime/config.json   # Live config (gitignored, mode 600) — single source of truth
├── requirements.txt
├── push_readings.py      # Scheduled capture + push
├── nginx/
│   └── default.conf      # HTTP→HTTPS redirect config
├── app/
│   ├── api.py            # FastAPI endpoints
│   └── static/
│       └── index.html    # Config web UI
└── gauge_reader/         # Detection library
    ├── __init__.py       # angle_to_value() helper
    ├── find_gauge_center.py
    ├── find_needle_radial.py
    ├── read_gauge.py
    └── value_filter.py   # EMA + median + spike rejection
```

## Config Reference (runtime/config.json)

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `point` | string | `"G-01"` | Gauge point identifier |
| `min_value` / `max_value` | float | `0` / `10` | Gauge value range |
| `min_angle` / `max_angle` | float | `45` / `315` | Needle angle range (degrees) |
| `center_offset_y` | float | `0` | Vertical center adjustment (px) |
| `inner_ratio` | float | `0.60` | Inner sampling radius fraction |
| `outer_ratio` | float | `0.80` | Outer sampling radius fraction |
| `blur_kernel` | int | `5` | Gaussian blur kernel (0 = skip) |
| `threshold_block` | int | `0` | Adaptive threshold block (0 = skip) |
| `threshold_c` | int | `5` | Adaptive threshold constant |
| `camera_id` | int | `0` | V4L2 device ID |
| `cam_resolution` | string | `"0x0"` | Capture resolution (0x0 = native) |
| `interval_seconds` | int | `3600` (code fallback); `300` in `config.json.example` | Push interval (scheduled pusher). Minimum 30; web UI slider 30..86400 step 30 |
| `automatic_reading` | bool | `true` | Enable scheduled automatic readings |
| `server_api_url` | string | `http://192.168.127.143:8082/api/receive_reading.php` | Server receive endpoint. Read only from `runtime/config.json` (edited via the edge UI → `POST /api/config`); container env vars are not consulted |
| `api_key` | string | `""` (code default); `CHANGE_ME` in `config.json.example` | Pre-shared API key, sent as `Authorization: Bearer <api_key>`; must match `EDGE_API_KEY` in the Windows `config\server.env` |
| `filter_alpha` | float | `0.15` | EMA smoothing rate |
| `filter_max_jump` | float | `1.5` | Spike rejection threshold |
| `filter_window` | int | `5` | Median filter window size |
| `learned_cal` | object | — | Per-point auto-cal params (set by Learn Calibration) |
