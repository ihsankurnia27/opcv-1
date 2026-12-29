# UVLS — Utility Logsheet Monitoring System

Record & view operational logsheet data across 3 shifts. Analog gauge meter reading via computer vision on the **edge device** (Orange Pi), pushing readings to the **native Windows app server**.

## Architecture

```
┌─ Edge (Orange Pi, 192.168.127.227) ──────────┐
│  :80 nginx (http→https redirect)             │
│  :8765 FastAPI + OpenCV (HTTPS)              │
│  USB camera on /dev/video1                   │
│  push_readings.py — periodic detect + POST   │
│  Containers: api, pusher, redirect           │
│  Auto-update: cron git pull every 10min      │
└────────────────┬───────────────────────────────┘
                 │ LAN 192.168.127.0/24
                 ▼
┌─ App Server (native Windows 11, DESKTOP-FGJLA08) ─┐
│  C:\opcv server\uvls-windows-1.0.0                │
│  Apache 2.4.72 + PHP 8.5 on :8082                │
│  MySQL 8.4 on 127.0.0.1:3310 (DB ua1-1)          │
│  Edge ingest: /api/receive_reading.php           │
└─────────────────────────────────────────────────────┘
```

**Edge → Server only.** Edge is active: captures, detects, pushes. Server passively receives.

- **Database Migration**: Added `image_path` column to `sheetsatu` table to store relative paths to annotated gauge images.
- **Data Management**: Admin sidebar has "DATA MANAGEMENT" section with "Data Templates" and "Data Readings" pages for CRUD operations.
- **Visual Audit**: Edge readings store and display annotated gauge images in the data readings dashboard.

## Quick Start

### 1. Windows server (the only app server)

The server runs as the native Windows bundle at `C:\opcv server\uvls-windows-1.0.0` on
`DESKTOP-FGJLA08` (Windows 11, PowerShell 5.1): Apache on `0.0.0.0:8082` and MySQL on
`127.0.0.1:3310` with database `ua1-1`. Full install and upgrade instructions are in
[windows/README.md](../windows/README.md).

```powershell
& 'C:/opcv server/uvls-windows-1.0.0/scripts/status.ps1'
& 'C:/opcv server/uvls-windows-1.0.0/scripts/verify.ps1'
& 'C:/opcv server/uvls-windows-1.0.0/scripts/backup.ps1'
```

If the server has not been installed yet, run `install.cmd` from
`C:\opcv server\uvls-windows-1.0.0` in an elevated Command Prompt or PowerShell
(the bundle ships in `dist/uvls-windows-1.0.0.zip`). See `windows/README.md` for details.

### 2. Edge (detection and scheduled pusher, Docker on the Orange Pi)

```bash
cd edge
docker network create uvls-net    # first time only
install -d -m 700 runtime && install -m 600 config.json.example runtime/config.json
# Set server_api_url, api_key, interval_seconds, automatic_reading in runtime/config.json
# (preferably through the edge web UI at https://192.168.127.227:8765).
docker compose up -d --build
```

Edge web UI: `https://192.168.127.227:8765` (HTTP port 80 redirects to HTTPS).
The scheduled pusher targets `http://192.168.127.143:8082/api/receive_reading.php`.

**Camera**: USB camera is usually `/dev/video1` (not video0). Set `"camera_id": 1` in
`runtime/config.json`. The Compose device list mounts `/dev/video1`, `/dev/video2`, and
`/dev/media1`.

### 3. (Dev) Push a test reading

```bash
cd edge
pip install opencv-python fastapi uvicorn
python push_readings.py --oneshot
```

### Edge upload configuration (single source of truth)

The upload URL, API key, interval, and automatic-reading toggle live only in
`edge/runtime/config.json` (mode 600), written atomically by the edge API (`POST /api/config` from
the edge web UI). Container environment variables are not used to override them.

| Key | Meaning |
|-----|---------|
| `server_api_url` | Receive endpoint; default `http://192.168.127.143:8082/api/receive_reading.php` |
| `api_key` | Bearer key; must match `EDGE_API_KEY` in the Windows bundle's `config\server.env` |
| `interval_seconds` | Scheduled interval; minimum 30, slider 30..86400 step 30, shipped example/live default 300, code fallback 3600 |
| `automatic_reading` | Boolean toggle for scheduled reads |

The pusher writes a heartbeat at most every 5 seconds, reloads `runtime/config.json` on every tick,
and reads immediately when enabled or when the interval has elapsed, so interval and toggle changes
take effect within one tick. Its status is served at `GET /api/pusher-status`
(`heartbeat`, `last_attempt`, `last_success`, `last_value`, `last_error`, `running`, `enabled`).
See `edge/README.md` for the edge details.

### Default Users

| Username | Password | Role |
|----------|----------|------|
| admin | admin | Admin |
| ut1 | ut1 | UT1 |
| ut2 | ut2 | UT2 |
| guest | guest | Guest |

## Features

**Logsheet Management**
- 3-shift data entry, per-role dashboards, date filtering, Excel export, Chart.js graphs

**Gauge Meter Reader (Server)**
- Manual upload → proxy to edge API → result with annotated image
- Edge Readings tab — latest pushes from Orange Pi
- Per-account config persistence via JSON files

**Gauge Meter Reader (Edge)**
- Config web UI at `https://<edge-ip>:8765`
- Periodic scheduled captures with configurable interval
- Local test-capture to verify calibration
- HTTP→HTTPS auto-redirect via nginx
- POSTs readings (value, angle, base64 annotated image) to server

## Gauge Detection Pipeline

1. Center detection (blob detector → HoughCircles fallback)
2. Frame resize to 480px internally for ~2× faster CV ops
3. Optional Gaussian blur + adaptive threshold
4. Radial sampling — pixel intensity along 360 rays
5. Darkest ray = needle position
6. Parabola fit for sub-degree precision
7. Linear interpolation with wrap-around → value
8. ValueFilter smoothing (median window + EMA + spike rejection)

## Shift Schedule

| Shift | Hours | Database column |
|-------|-------|------------------|
| 1 | 07:00 – 14:59 | `shift_satu` |
| 2 | 15:00 – 22:59 | `shift_dua` |
| 3 | 23:00 – 06:59 | `shift_tiga` |

The boundaries are implemented in `proses_testing.php` and `api/receive_reading.php`
(`$current_time = (int)date('Hi')`: `>= 700 && < 1500` → shift 1,
`>= 1500 && < 2300` → shift 2, otherwise shift 3) using `Asia/Jakarta` time.

## Database

- `login` — users (Admin, UT1, UT2, Guest)
- `sheetsatu` — main data (template rows with NULL tanggal, cloned per date)
- `sheetsatu_ignore` — alert suppression rows
- `logsheet` — legacy table

## Project Layout

```
├── server/                  # PHP/MySQL web app (staged into the Windows bundle)
│   ├── api/receive_reading.php  # Edge push endpoint (Bearer EDGE_API_KEY)
│   ├── testing.php          # Upload + edge readings tab
│   ├── proses_testing.php   # Upload → edge API via proxy
│   ├── proxy_detect.php     # PHP→FastAPI proxy (env URL)
│   ├── gauge_api.php        # Gauge API URL/TLS helpers
│   ├── Dockerfile           # LEGACY Docker development only (not in Windows bundle)
│   ├── docker-compose.yml   # LEGACY Docker development only (not in Windows bundle)
│   ├── docker-entrypoint-app.sh  # LEGACY Docker development only (not in Windows bundle)
│   └── ... all PHP/JS/CSS ...
│
├── edge/                    # Edge device stack (Orange Pi)
│   ├── docker-compose.yml   # api + pusher + redirect services
│   ├── Dockerfile.edge      # Python 3.12 + OpenCV
│   ├── config.json.example  # Template with no secrets
│   ├── push_readings.py     # Scheduled pusher
│   ├── nginx/default.conf   # HTTP→HTTPS redirect
│   ├── app/api.py           # FastAPI endpoints
│   ├── app/static/
│   │   └── index.html       # Config web UI (light theme)
│   └── gauge_reader/        # Detection library (includes value_filter.py)
│
├── windows/                 # Native Windows bundle (builder, scripts, README.md)
├── .gitignore
├── edge/README.md           # Edge deployment docs
└── server/README.md         # This file
```

## Git & Deployment Workflow

### 1. Development
Edit code on the development host, commit, and push to origin.

```bash
git add -A
git commit -m "feat: description"
git push
```

### 2. Server deployment (native Windows server)
Build the bundle on the development host and deploy on the Windows host as described in
`windows/README.md`:

```bash
python windows/build_bundle.py
# -> dist/uvls-windows-1.0.0.zip + dist/uvls-windows-1.0.0.zip.sha256
```

The Windows bundle stages `server/` as its web application (`app\`) and includes the pre-built
CSS/JS/vendor assets, so run `cd server && npm install && npx gulp build` before building the bundle
whenever front-end sources changed. The legacy Docker files are not used for deployment.

### 3. Edge deployment (Orange Pi)
The edge device is the Orange Pi at `192.168.127.227`; its cron pulls the repository every 10
minutes and rebuilds the edge containers. Manual update:

```bash
ssh root@192.168.127.227 "cd /root/opcv-1 && git pull && cd /root/edge && docker compose up -d --build"
```

## Environment Variables

### Windows server (`C:\opcv server\uvls-windows-1.0.0\config\server.env`)

Read by `config\env.php` (the PHP `auto_prepend_file`). Values are generated by `install.ps1`; no
real secret is stored in this document.

| Variable | Purpose |
|----------|---------|
| `APP_TIMEZONE` | PHP timezone (`Asia/Jakarta`) |
| `MYSQL_TIMEZONE` | MySQL session timezone (`+07:00`) |
| `DB_HOST` | MySQL host (`127.0.0.1`) |
| `DB_PORT` | MySQL port (`3310`) |
| `DB_NAME` | Database (`ua1-1`) |
| `DB_USER` | Application database user (`uvls_app`) |
| `DB_PASS` | Application database password |
| `MYSQL_ROOT_USER` / `MYSQL_ROOT_PASS` | Local MySQL root credentials |
| `GAUGE_API_URL` | Edge detection endpoint (`https://edge-gauge:8765/detect`) |
| `GAUGE_API_RESOLVE` | `edge-gauge:8765:<EdgeHost>` mapping |
| `GAUGE_API_CA_FILE` | Path to the fetched edge certificate (`<bundle>\config\edge-cert.pem`) |
| `EDGE_API_KEY` | Shared Bearer key accepted by `api/receive_reading.php`; must match `api_key` in `edge/runtime/config.json` |

### Edge (`edge/runtime/config.json`)

| Key | Default | Description |
|-----|---------|-------------|
| `server_api_url` | `http://192.168.127.143:8082/api/receive_reading.php` | Server receive endpoint |
| `api_key` | `""` (set in the UI; must match the Windows `EDGE_API_KEY`) | Shared API key for auth |
| `interval_seconds` | `300` in the shipped example/live config; code fallback `3600` | Push interval in seconds (min 30) |
| `automatic_reading` | `true` | Enable scheduled reads |

## Notes

- Auth uses plaintext passwords (as-shipped)
- Edge web UI is served on HTTPS port 8765; port 80 only redirects HTTP→HTTPS
- `.gitignore` excludes `config.json` and `runtime/config.json` (secrets) — always use `config.json.example` as template
- The legacy Docker server files are kept for development only and are not part of the Windows bundle
