import numpy as np
import cv2

from gauge_reader.draw import draw_needle  # noqa: F401 — re-exported for legacy callers
from gauge_reader.radial_sampling import sample_radial, radial_scores


def _preprocess(image, blur_kernel=5, threshold_block=0, threshold_c=5):
    """Grayscale + optional blur + optional adaptive threshold. Returns (gray, h, w)."""
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    if blur_kernel > 0:
        k = blur_kernel if blur_kernel % 2 == 1 else blur_kernel + 1
        gray = cv2.GaussianBlur(gray, (k, k), 0)
    if threshold_block > 0:
        b = threshold_block if threshold_block % 2 == 1 else threshold_block + 1
        gray = cv2.adaptiveThreshold(gray, 255, cv2.ADAPTIVE_THRESH_MEAN_C,
                                     cv2.THRESH_BINARY, b, threshold_c)
    return gray


def _sample_radial(gray, cx, cy, radius, inner_ratio, outer_ratio):
    """Compatibility wrapper returning the centre-ray samples.

    Sampling is no longer clipped to the image edge.  Invalid points are NaN,
    allowing callers to account for coverage instead of treating a border pixel
    as part of every ray.
    """
    return sample_radial(gray, cx, cy, radius, inner_ratio, outer_ratio)[:, :, 2]


def compute_variance_profile(image, cx, cy, radius,
                              inner_ratio=0.75, outer_ratio=0.95,
                              blur_kernel=5, threshold_block=0, threshold_c=5):
    """Compute radial variance profile (360 values) for a gauge.

    Returns (variances, smoothed) tuple:
      variances:  raw variance per angle
      smoothed:   5-element moving average (no boundary effects, 360 elements)
    Both are length-360 numpy arrays.
    Returns (None, None) if image is too uniform.
    """
    gray = _preprocess(image, blur_kernel, threshold_block, threshold_c)
    intensities = _sample_radial(gray, cx, cy, radius, inner_ratio, outer_ratio)
    variances = np.nanvar(intensities.astype(np.float32), axis=1)
    if not np.isfinite(variances).any() or np.nanmedian(variances) < 10.0:
        return None, None
    variances = np.nan_to_num(variances, nan=float(np.nanmedian(variances)))
    kernel = np.ones(5) / 5
    triple = np.concatenate([variances, variances, variances])
    smoothed = np.convolve(triple, kernel, mode='same')[360:720]
    return variances, smoothed


def find_needle_angle(image, cx, cy, radius, inner_ratio=0.60, outer_ratio=0.80,
                      blur_kernel=5, threshold_block=0, threshold_c=5):
    """Detect needle angle via radial line pixel sampling.

    Samples grayscale intensity along radial lines from center to perimeter
    for 360 angles. The darkest line (minimum mean intensity) is the needle.

    inner_ratio, outer_ratio: sampling radii as fraction of gauge radius.
    inner_ratio=0.60 avoids center pin, outer_ratio=0.80 avoids tick marks.

    blur_kernel: Gaussian blur kernel size (0 = skip blur).
    threshold_block: adaptive threshold block size (0 = skip threshold).
    threshold_c: constant subtracted from local mean.

    Returns angle in image coordinates (0 = right, 90 = down, 180 = left,
    270 = up), matching OpenCV's ``atan2(dy, dx)`` convention.
    """
    gray = _preprocess(image, blur_kernel, threshold_block, threshold_c)
    result = _robust_radial_angle(gray, cx, cy, radius, inner_ratio, outer_ratio)
    return result[0] if result is not None else None


def _robust_radial_angle(gray, cx, cy, radius, inner_ratio, outer_ratio):
    """Return ``(angle, confidence)`` using weighted multi-ray scoring."""
    scores, coverage = radial_scores(gray, cx, cy, radius, inner_ratio, outer_ratio)
    valid = np.isfinite(scores)
    if not np.any(valid):
        return None
    filled = np.where(valid, scores, np.nanmedian(scores[valid]))
    smoothed = np.convolve(np.concatenate([filled, filled, filled]),
                           np.ones(5) / 5, mode="same")[360:720]
    best_idx = int(np.argmin(smoothed))
    idx = np.arange(best_idx - 2, best_idx + 3)
    coeffs = np.polyfit(idx, smoothed[idx % 360], 2)
    refined = float(best_idx)
    if coeffs[0] > 0:
        refined = float(np.clip(-coeffs[1] / (2 * coeffs[0]), idx[0], idx[-1]) % 360)
    baseline = float(np.median(smoothed[valid]))
    spread = float(np.median(np.abs(smoothed[valid] - baseline)))
    contrast = max(0.0, baseline - smoothed[best_idx]) / max(1.0, abs(baseline))
    prominence = max(0.0, baseline - smoothed[best_idx]) / max(1.0, 2 * spread)
    confidence = float(np.clip(0.55 * min(1, 8 * contrast) +
                              0.45 * min(1, prominence), 0, 1))
    confidence *= float(np.clip(coverage[best_idx], 0, 1))
    return refined, confidence


def detect_scale_range(image, cx, cy, radius,
                       inner_ratio=0.75, outer_ratio=0.95,
                       min_gap_deg=25, variance_ratio=0.35,
                       blur_kernel=5, threshold_block=0, threshold_c=5):
    """Detect min/max gauge angles from tick-mark variance gap.

    Scale tick marks create high pixel variance along radial rays.
    The gap between scale ends has low variance. Finds the largest
    contiguous low-variance gap and maps edges to min/max angle.

    Returns (min_angle, max_angle) or None if no valid gap found.
    """
    gray = _preprocess(image, blur_kernel, threshold_block, threshold_c)
    intensities = _sample_radial(gray, cx, cy, radius, inner_ratio, outer_ratio)

    # Variance per angle: tick marks = high variance, gap = low variance
    variances = np.nanvar(intensities.astype(np.float32), axis=1)

    # Guard: image too uniform (no scale marks)
    if not np.isfinite(variances).any() or np.nanmedian(variances) < 10.0:
        return None
    variances = np.nan_to_num(variances, nan=float(np.nanmedian(variances)))

    # Smooth variance to suppress needle dip
    kernel = np.ones(5) / 5
    triple = np.concatenate([variances, variances, variances])
    smoothed = np.convolve(triple, kernel, mode='same')[360:720]

    # Adaptive threshold: low variance = below fraction of median
    threshold = np.median(smoothed) * variance_ratio
    is_low = smoothed < threshold

    # Find contiguous low-variance gaps with wrap-around handling
    extended = np.concatenate([is_low, is_low])  # 720 elements
    gaps = []
    start = None
    for i in range(len(extended)):
        if extended[i] and start is None:
            start = i
        elif not extended[i] and start is not None:
            gaps.append((start, i))
            start = None
    if start is not None:
        gaps.append((start, len(extended)))

    # Filter and pick largest valid gap
    best_gap = None
    best_len = 0
    for gs, ge in gaps:
        length = ge - gs
        if min_gap_deg <= length <= 180 and length > best_len:
            best_gap = (gs, ge)
            best_len = length

    if best_gap is None:
        return None

    gs, ge = best_gap

    if ge > 360:
        # Gap wraps around 0°
        min_angle = round((ge - 360) % 360, 1)
        max_angle = round(gs % 360, 1)
    else:
        # Gap doesn't wrap — scale wraps the other way
        min_angle = round(ge % 360, 1)
        max_angle = round(gs % 360, 1)

    return (min_angle, max_angle)


def learn_gap_params(variance_profile, user_min_angle, user_max_angle):
    """Given a smoothed variance profile (360 values) and user-indicated min/max
    angles, compute optimal detection params for this gauge.

    The dead zone between the scale ends runs clockwise from user_max_angle to
    user_min_angle, so that is the low-variance region to measure.

    Returns dict with:
      variance_ratio:  gap_variance_median / overall_median  (tuned threshold)
      min_gap_deg:     minimum accepted gap length in degrees (80% of the gap)
    """
    user_min_angle = int(round(user_min_angle % 360))
    user_max_angle = int(round(user_max_angle % 360))
    gap_angles = []
    i = user_max_angle
    while i != user_min_angle:
        gap_angles.append(i)
        i = (i + 1) % 360
    if not gap_angles:
        gap_angles = list(range(360))
    gap_median = float(np.median(variance_profile[gap_angles]))
    overall_median = float(np.median(variance_profile))
    if overall_median > 0:
        variance_ratio = max(0.05, min(0.95, gap_median / overall_median))
    else:
        variance_ratio = 0.1
    return {
        "variance_ratio": round(variance_ratio, 4),
        "min_gap_deg": max(10, min(180, int(round(len(gap_angles) * 0.8)))),
    }
