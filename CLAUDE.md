# CLAUDE.md

## Project Overview

Utility Logsheet Monitoring System (UVLS) — analog gauge meter reading via computer vision.
Two hosts on the current LAN (`192.168.127.0/24`):

- **Edge** (Orange Pi, `192.168.127.227`): Python FastAPI + OpenCV on HTTPS `:8765`, nginx HTTP `:80` redirect, USB camera, and the scheduled pusher. Runs in Docker on the Pi.
- **App server** (native Windows 11 host `DESKTOP-FGJLA08`, `192.168.127.143:8082`): Apache 2.4.72 + PHP 8.5.14 + MySQL 8.4.13.1, deployed as the native Windows bundle at `C:\opcv server\uvls-windows-1.0.0` (no Docker, WSL, Hyper-V, Node.js, or internet on the target).

The development host is the git origin. The operator runbook is `windows/README.md`; the application docs are in `server/README.md`.

## Architecture

| Layer | Address | Stack |
|-------|---------|-------|
| Edge (Orange Pi) | `192.168.127.227` | FastAPI + OpenCV HTTPS `:8765`, nginx `:80` redirect, USB camera `/dev/video1`, scheduled pusher |
| App server (Windows 11, `DESKTOP-FGJLA08`) | `192.168.127.143:8082` | Native Windows bundle: Apache 2.4.72 + PHP 8.5.14, MySQL 8.4 on `127.0.0.1:3310`, database `ua1-1` |
| Development host | LAN address varies | Git origin and development environment |

Edge upload target: `http://192.168.127.143:8082/api/receive_reading.php`.

## Key Files

| File | Role |
|------|------|
| `server/` | PHP/MySQL web app (port 8082); staged into the Windows bundle by `windows/build_bundle.py` |
| `edge/` | Python FastAPI gauge detection (port 8765) |
| `windows/` | Native Windows bundle builder, scripts, and operator runbook (`windows/README.md`) |
| `server/README.md` | Server/application docs |
| `edge/README.md` | Edge deployment docs |
| `README.local.md` | **Infrastructure secrets — gitignored** |
| `.gitignore` | Excludes `config.json`, `runtime/config.json`, `.env`, `README.local.md` |

## Dev Workflow

```
Development host: edit → commit → push
Edge device: cron git pull every 10 min → docker compose up -d --build on the Orange Pi
Windows server: build the bundle with `python windows/build_bundle.py` → deploy on the Windows host
```

## Network

- Current LAN: `192.168.127.0/24`.
- Edge Pi: `192.168.127.227`; native Windows app server: `192.168.127.143:8082` (`DESKTOP-FGJLA08`).
- Use only these addresses in deployment instructions.

## Deployment

### 1. Server (native Windows bundle at `C:\opcv server\uvls-windows-1.0.0`)

The only app server is the native Windows server. Do not use the legacy Docker files
(`server/Dockerfile`, `server/docker-compose.yml`, `server/docker-entrypoint-app.sh`)
for deployment; they are kept for Docker development only and are not part of the Windows bundle.
Install, upgrade, backup/restore, service mode, edge settings, and troubleshooting are documented in
`windows/README.md`.

Copy-paste lifecycle commands (run on the Windows host; install/start/stop need an elevated PowerShell):

```powershell
& 'C:/opcv server/uvls-windows-1.0.0/scripts/status.ps1'
& 'C:/opcv server/uvls-windows-1.0.0/scripts/verify.ps1'
& 'C:/opcv server/uvls-windows-1.0.0/scripts/backup.ps1'
```

Build the bundle on the development host with `python windows/build_bundle.py`
(output `dist/uvls-windows-1.0.0.zip` and `.sha256`).

### 2. Edge (`192.168.127.227`)

The Orange Pi runs only the edge containers (`api`, `pusher`, `redirect`) from
`edge/docker-compose.yml` on the external `uvls-net` Docker network. The edge upload settings have a
single source of truth: `edge/runtime/config.json` (mode 600), edited through the edge web UI
(`https://192.168.127.227:8765` → `POST /api/config`). Keys: `server_api_url`, `api_key`,
`interval_seconds` (minimum 30; slider 30..86400 step 30; shipped example/live default 300; code
fallback 3600), `automatic_reading`.

```bash
ssh root@192.168.127.227
cd /root/opcv-1/edge
docker network create uvls-net           # first time only
install -d -m 700 runtime && install -m 600 config.json.example runtime/config.json   # first time only; then set the key/URL in the UI
docker compose up -d --build
```

The pusher writes a heartbeat at most every 5 seconds, reloads `runtime/config.json` on every
heartbeat tick, and reads immediately when automatic readings are enabled or the interval has
elapsed. Interval and toggle changes take effect within one tick. Check it at `GET /api/pusher-status`
(`https://192.168.127.227:8765/api/pusher-status`) or with `docker logs --tail 100 uvls-edge-pusher`.

## Database

- **DB**: `ua1-1` on MySQL `127.0.0.1:3310` (Windows bundle); timezone `Asia/Jakarta` / MySQL `+07:00`
- **Tables**: `login` (users), `sheetsatu` (data with templates), `sheetsatu_ignore`, `logsheet` (legacy)
- See `server/README.md` and `server/AGENTS.md` for schema details

## Known Issues

- SQL injection in multiple PHP files (raw `$_POST`/`$_GET`)
- Plaintext seed passwords in `fbd_storage.sql`
- Exports are HTML tables named `.xls` (not true XLSX)
- Legacy Docker files in `server/` are not part of the Windows bundle; do not deploy them.
