"""Shared configuration coercion and validation helpers."""

from __future__ import annotations

from math import isfinite
from typing import Any


def as_bool(value: Any, default: bool = False) -> bool:
    if value is None:
        return default
    if isinstance(value, str):
        normalized = value.strip().lower()
        if normalized in {"1", "true", "yes", "on"}:
            return True
        if normalized in {"0", "false", "no", "off", ""}:
            return False
    return bool(value)


def as_int(value: Any, default: int) -> int:
    try:
        return int(float(value))
    except (TypeError, ValueError, OverflowError):
        return default


def as_float(value: Any, default: float) -> float:
    try:
        number = float(value)
        return number if isfinite(number) else default
    except (TypeError, ValueError, OverflowError):
        return default


def normalize_config(cfg: dict[str, Any]) -> dict[str, Any]:
    """Coerce values coming from JSON or HTML forms to stable Python types."""
    out = dict(cfg)
    bool_keys = ("circle_adaptive_thresh", "use_clahe", "use_difference_ref",
                 "cam_auto_exposure", "use_roi", "automatic_reading")
    int_keys = ("camera_id", "cam_brightness", "cam_contrast", "cam_gain",
                "cam_exposure_absolute", "blur_kernel", "threshold_block",
                "threshold_c", "circle_dilate", "filter_window")
    float_keys = ("min_value", "max_value", "min_angle", "max_angle",
                  "center_offset_y", "inner_ratio", "outer_ratio",
                  "circle_hough_param1", "circle_hough_param2", "circle_hough_dp",
                  "circle_canny_low", "circle_canny_high", "circle_clahe_clip",
                  "circle_min_circularity", "circle_min_dist_ratio",
                  "circle_min_radius_ratio", "circle_max_radius_ratio",
                  "filter_alpha", "filter_max_jump", "center_ema",
                  "angle_kalman_R", "angle_kalman_Q", "angle_kalman_dt",
                  "roi_margin", "min_confidence")
    for key in bool_keys:
        if key in out:
            out[key] = as_bool(out[key])
    for key in int_keys:
        if key in out and out[key] not in (None, ""):
            out[key] = as_int(out[key], -1 if key.startswith("cam_") else 0)
    for key in float_keys:
        if key in out and out[key] not in (None, ""):
            out[key] = as_float(out[key], 0.0)
    return out


def parse_resolution(value: Any) -> tuple[int, int] | None:
    if not value or value in ("0x0", "auto", "Auto (native)"):
        return None
    try:
        width, height = str(value).lower().split("x", 1)
        width, height = int(width), int(height)
        if width > 0 and height > 0:
            return width, height
    except (TypeError, ValueError):
        pass
    return None
