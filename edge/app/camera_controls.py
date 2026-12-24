"""V4L2 camera control discovery, application, and readback.

OpenCV's CAP_PROP_* controls are backend-dependent and often use different
units from the UVC V4L2 controls.  This module uses v4l2-ctl when available so
that the values shown by the UI are the values actually applied by the driver.
"""

from __future__ import annotations

import re
import shutil
import subprocess
from dataclasses import asdict, dataclass
from typing import Any


@dataclass
class CameraControl:
    name: str
    value: int | float | bool | None
    minimum: int | float | None = None
    maximum: int | float | None = None
    step: int | float | None = None
    default: int | float | bool | None = None
    menu: dict[int, str] | None = None
    active: bool = True

    def as_dict(self):
        return asdict(self)


# UI/config names -> V4L2 names. The old config names remain the public API.
CONTROL_NAMES = {
    "brightness": "brightness",
    "contrast": "contrast",
    "gain": "gain",
    "exposure_absolute": "exposure_time_absolute",
    "auto_exposure": "auto_exposure",
}


def device_path(camera_id: int | str) -> str:
    value = str(camera_id)
    return value if value.startswith("/dev/") else f"/dev/video{int(value)}"


def _binary() -> str:
    path = shutil.which("v4l2-ctl")
    if not path:
        raise RuntimeError("v4l2-ctl is not installed")
    return path


def _run(device: str, *args: str, timeout: float = 3.0) -> str:
    proc = subprocess.run(
        [_binary(), "-d", device, *args],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    output = (proc.stdout + proc.stderr).strip()
    if proc.returncode:
        raise RuntimeError(output or f"v4l2-ctl exited with {proc.returncode}")
    return output


def _parse_capture_sizes(text: str) -> list[tuple[int, int]]:
    """Return discrete sizes for MJPEG (the reader's preferred format)."""
    formats: dict[str, set[tuple[int, int]]] = {}
    fmt = None
    for line in text.splitlines():
        match = re.match(r"\s*\[\d+\]: '([^']+)'", line)
        if match:
            fmt = match[1]
            formats.setdefault(fmt, set())
        elif fmt is not None:
            match = re.search(r"Size:\s+Discrete (\d+)x(\d+)", line)
            if match:
                formats[fmt].add((int(match[1]), int(match[2])))
            elif 'Size:' in line:
                # Stepwise/continuous modes are not an exclusive list.
                return []
    sizes = formats.get('MJPG') or set().union(*formats.values())
    return sorted(sizes, key=lambda size: (size[0] * size[1], size))


def list_capture_sizes(camera_id: int | str) -> list[tuple[int, int]]:
    return _parse_capture_sizes(_run(device_path(camera_id), '--list-formats-ext'))


def _number(value: str) -> int | float | None:
    try:
        return int(value) if re.fullmatch(r"[-+]?\d+", value) else float(value)
    except (TypeError, ValueError):
        return None


def _parse_controls(text: str) -> dict[str, CameraControl]:
    controls: dict[str, CameraControl] = {}
    # Example: brightness 0x00980900 (int) : min=-128 max=127 step=1 default=0 value=74
    pattern = re.compile(
        r"^\s*(?P<name>[\w_]+).*?\((?P<kind>int|bool|menu|intmenu|button)\)\s*:"
        r"(?P<body>.*)$"
    )
    for line in text.splitlines():
        match = pattern.match(line)
        if not match:
            continue
        body = match.group("body")
        def field(name):
            m = re.search(rf"\b{name}=([^\s]+)", body)
            return _number(m.group(1)) if m else None
        value = field("value")
        if match.group("kind") == "bool" and value is not None:
            value = bool(value)
        controls[match.group("name")] = CameraControl(
            name=match.group("name"), value=value,
            minimum=field("min"), maximum=field("max"), step=field("step"),
            default=field("default"), active="inactive" not in body,
        )
    return controls


def list_controls(camera_id: int | str) -> list[dict[str, Any]]:
    """Return driver controls and their actual current values."""
    controls = _parse_controls(_run(device_path(camera_id), "--list-ctrls"))
    return [c.as_dict() for c in controls.values()]


def read_controls(camera_id: int | str) -> dict[str, Any]:
    controls = _parse_controls(_run(device_path(camera_id), "--list-ctrls"))
    result: dict[str, Any] = {}
    for public, v4l2 in CONTROL_NAMES.items():
        control = controls.get(v4l2)
        if control is not None:
            result[public] = control.as_dict()
    return result


def _as_bool(value: Any) -> bool:
    if isinstance(value, str):
        return value.strip().lower() in {"1", "true", "yes", "on"}
    return bool(value)


def apply_controls(camera_id: int | str, config: dict[str, Any]) -> dict[str, Any]:
    """Apply configured controls and return read-back values.

    Values of -1 mean "leave the driver value alone" for numeric controls.
    Auto exposure uses the V4L2 menu semantics: 1=manual and 3=aperture
    priority. Exposure time is only written in manual mode.
    """
    device = device_path(camera_id)
    current = read_controls(camera_id)
    updates: list[str] = []
    for public in ("brightness", "contrast", "gain"):
        value = config.get(f"cam_{public}", -1)
        if value not in (None, "", -1, "-1") and public in current:
            updates.append(f"{CONTROL_NAMES[public]}={int(float(value))}")
    if "auto_exposure" in current and "cam_auto_exposure" in config:
        mode = 3 if _as_bool(config["cam_auto_exposure"]) else 1
        if current["auto_exposure"]["value"] != mode:
            _run(device, f"--set-ctrl=auto_exposure={mode}")
    auto = _as_bool(config.get("cam_auto_exposure", True))
    exposure = config.get("cam_exposure_absolute", -1)
    if not auto and exposure not in (None, "", -1, "-1") and "exposure_absolute" in current:
        updates.append(f"{CONTROL_NAMES['exposure_absolute']}={int(float(exposure))}")
    if updates:
        _run(device, "--set-ctrl=" + ",".join(updates))
    return read_controls(camera_id)


def control_signature(config: dict[str, Any]) -> tuple[Any, ...]:
    return tuple(config.get(k) for k in (
        "camera_id", "cam_brightness", "cam_contrast", "cam_gain",
        "cam_auto_exposure", "cam_exposure_absolute", "cam_resolution",
    ))
