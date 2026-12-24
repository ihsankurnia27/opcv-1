"""Robust radial sampling helpers shared by needle detectors."""

import numpy as np


def _weighted_median(values, weights):
    """Return a weighted median, ignoring non-finite values."""
    values = np.asarray(values, dtype=float)
    weights = np.asarray(weights, dtype=float)
    valid = np.isfinite(values) & np.isfinite(weights) & (weights > 0)
    if not np.any(valid):
        return np.nan
    values = values[valid]
    weights = weights[valid]
    order = np.argsort(values)
    values = values[order]
    weights = weights[order]
    return float(values[np.searchsorted(np.cumsum(weights), weights.sum() * 0.5)])


def sample_radial(gray, cx, cy, radius, inner_ratio, outer_ratio,
                  n_angles=360, ray_offsets=(-2, -1, 0, 1, 2)):
    """Sample an annulus without clipping out-of-frame coordinates.

    The returned array has shape ``(n_angles, n_samples)``.  Out-of-frame
    samples are NaN rather than being repeated from an edge pixel; callers can
    therefore reject rays with insufficient coverage instead of mistaking the
    image border for a dark needle.
    """
    gray = np.asarray(gray)
    h, w = gray.shape[:2]
    r_inner = max(0, int(round(radius * inner_ratio)))
    r_outer = max(r_inner, int(round(radius * outer_ratio)))
    radii = np.arange(r_inner, r_outer + 1, dtype=float)
    angles = np.deg2rad(np.arange(n_angles, dtype=float))
    offsets = np.asarray(ray_offsets, dtype=float)
    result = np.full((n_angles, len(radii), len(offsets)), np.nan,
                     dtype=np.float32)

    for ray_index, offset in enumerate(offsets):
        theta = angles + np.deg2rad(offset)
        xs = cx + np.cos(theta)[:, None] * radii[None, :]
        ys = cy + np.sin(theta)[:, None] * radii[None, :]
        valid = ((xs >= 0) & (xs < w) & (ys >= 0) & (ys < h))
        xi = np.clip(np.rint(xs), 0, w - 1).astype(int)
        yi = np.clip(np.rint(ys), 0, h - 1).astype(int)
        sampled = gray[yi, xi].astype(np.float32)
        result[:, :, ray_index] = np.where(valid, sampled, np.nan)
    return result


def radial_scores(gray, cx, cy, radius, inner_ratio, outer_ratio,
                  min_coverage=0.70):
    """Return robust intensity score and coverage for every angle.

    Each ray is reduced with a median over radius and the five neighbouring
    rays are combined with a centre-weighted median.  This is resistant to
    isolated tick marks and small gaps in a painted needle.
    """
    samples = sample_radial(gray, cx, cy, radius, inner_ratio, outer_ratio)
    coverage = np.mean(np.isfinite(samples[:, :, 2]), axis=1)
    ray_medians = np.full((samples.shape[0], samples.shape[2]), np.nan,
                          dtype=float)
    for ray_index in range(samples.shape[2]):
        values = samples[:, :, ray_index]
        has_values = np.any(np.isfinite(values), axis=1)
        ray_medians[has_values, ray_index] = np.nanmedian(
            values[has_values], axis=1)
    ray_weights = np.array([0.12, 0.22, 0.32, 0.22, 0.12], dtype=float)
    scores = np.array([
        _weighted_median(row, ray_weights) if coverage[i] >= min_coverage
        else np.nan
        for i, row in enumerate(ray_medians)
    ], dtype=float)
    return scores, coverage
