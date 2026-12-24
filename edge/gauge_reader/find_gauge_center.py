"""Gauge center detection: Canny+HoughCircles → contour → temporal prior cascade."""

import cv2
import numpy as np


def _hough_circles(
    gray,
    image_w,
    image_h,
    dp=1.2,
    param1=100,
    param2=50,
    min_dist_ratio=0.3,
    min_radius_ratio=0.05,
    max_radius_ratio=0.45,
    canny_low=50,
    canny_high=150,
):
    """Canny edge + HoughCircles with gradient voting."""
    edges = cv2.Canny(gray, canny_low, canny_high)
    circles = cv2.HoughCircles(
        gray,
        cv2.HOUGH_GRADIENT,
        dp=dp,
        minDist=max(1, int(min(image_w, image_h) * min_dist_ratio)),
        param1=param1,
        param2=param2,
        minRadius=max(1, int(min(image_w, image_h) * min_radius_ratio)),
        maxRadius=max(1, int(min(image_w, image_h) * max_radius_ratio)),
    )
    if circles is not None and len(circles) > 0:
        # Hough's first result is not guaranteed to be the gauge.  Prefer the
        # candidate with the strongest circumferential edge support and reject
        # circles clipped by the image boundary.
        candidates = []
        angles = np.deg2rad(np.arange(0, 360, 5))
        for c in circles[0]:
            cx, cy, radius = map(float, c)
            margin = min(cx - radius, cy - radius,
                         image_w - 1 - cx - radius,
                         image_h - 1 - cy - radius)
            if margin < -2:
                continue
            xs = np.rint(cx + radius * np.cos(angles)).astype(int)
            ys = np.rint(cy + radius * np.sin(angles)).astype(int)
            valid = ((xs >= 1) & (xs < image_w - 1) &
                     (ys >= 1) & (ys < image_h - 1))
            if not np.any(valid):
                continue
            support = np.mean(edges[ys[valid], xs[valid]] > 0)
            # A small boundary penalty avoids selecting a clipped rim.
            boundary_penalty = np.clip(margin / max(1.0, radius), 0.0, 1.0)
            score = float(support) * (0.5 + 0.5 * boundary_penalty)
            candidates.append((score, cx, cy, radius))
        if candidates:
            _, cx, cy, radius = max(candidates, key=lambda item: item[0])
            return int(cx), int(cy), int(radius)
    return None


def _contour_circularity(
    gray,
    image_w,
    image_h,
    min_radius_ratio=0.05,
    max_radius_ratio=0.45,
    min_circularity=0.7,
    canny_low=50,
    canny_high=150,
    use_adaptive=False,
    edge_dilate=0,
):
    """Find largest contour with circularity > 0.7, fit enclosing circle."""
    if use_adaptive:
        edges = cv2.adaptiveThreshold(
            gray, 255, cv2.ADAPTIVE_THRESH_GAUSSIAN_C, cv2.THRESH_BINARY, 11, 2
        )
        edges = cv2.bitwise_not(edges)
    else:
        edges = cv2.Canny(gray, canny_low, canny_high)

    if edge_dilate > 0:
        kernel = np.ones((edge_dilate, edge_dilate), np.uint8)
        edges = cv2.dilate(edges, kernel, iterations=1)

    contours, _ = cv2.findContours(edges, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    best = None
    best_score = 0
    reference_dim = min(image_w, image_h)
    min_area = np.pi * (reference_dim * min_radius_ratio) ** 2
    max_area = np.pi * (reference_dim * max_radius_ratio) ** 2
    for cnt in contours:
        area = cv2.contourArea(cnt)
        if area < min_area or area > max_area:
            continue
        perimeter = cv2.arcLength(cnt, True)
        if perimeter < 1:
            continue
        circularity = 4 * np.pi * area / (perimeter * perimeter)
        if circularity > min_circularity and circularity > best_score:
            best_score = circularity
            best = cnt
    if best is not None:
        (cx, cy), radius = cv2.minEnclosingCircle(best)
        return int(cx), int(cy), int(radius)
    return None


def find_gauge_center(image, prev_center=None, ema_alpha=0.3, use_clahe=True, **kwargs):
    """Locate gauge center & radius with three-strategy cascade.

    Strategies in order:
      A: Canny edge → HoughCircles with gradient voting
      B: Canny edge → largest circular contour → minEnclosingCircle
      C: Temporal prior (EMA-predicted center from previous frames)

    Args:
        image: BGR numpy array
        prev_center: optional (cx, cy, radius) from previous frame
        ema_alpha: not used directly here — caller applies EMA
        use_clahe: whether to apply CLAHE before detection
        **kwargs:
            circle_hough_dp (default 1.2)
            circle_hough_param1 (default 100)
            circle_hough_param2 (default 50)
            circle_min_dist_ratio (default 0.3)
            circle_min_radius_ratio (default 0.05)
            circle_max_radius_ratio (default 0.45)
            circle_min_circularity (default 0.7)
            circle_canny_low (default 50)
            circle_canny_high (default 150)
            circle_adaptive_thresh (default False)
            circle_dilate (default 0)
            circle_clahe_clip (default 2.0)

    Returns:
        (cx, cy, radius) or None
    """
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    h, w = gray.shape[:2]

    if use_clahe:
        clahe = cv2.createCLAHE(
            clipLimit=kwargs.get("circle_clahe_clip", 2.0), tileGridSize=(8, 8)
        )
        gray = clahe.apply(gray)

    # Strategy A: HoughCircles on Canny edges
    hough_result = _hough_circles(
        gray,
        w,
        h,
        dp=kwargs.get("circle_hough_dp", 1.2),
        param1=kwargs.get("circle_hough_param1", 100),
        param2=kwargs.get("circle_hough_param2", 50),
        min_radius_ratio=kwargs.get("circle_min_radius_ratio", 0.05),
        max_radius_ratio=kwargs.get("circle_max_radius_ratio", 0.45),
        canny_low=kwargs.get("circle_canny_low", 50),
        canny_high=kwargs.get("circle_canny_high", 150),
    )
    if hough_result is not None:
        return hough_result

    # Strategy B: Contour circularity
    contour_result = _contour_circularity(
        gray,
        w,
        h,
        min_radius_ratio=kwargs.get("circle_min_radius_ratio", 0.05),
        max_radius_ratio=kwargs.get("circle_max_radius_ratio", 0.45),
        min_circularity=kwargs.get("circle_min_circularity", 0.7),
        canny_low=kwargs.get("circle_canny_low", 50),
        canny_high=kwargs.get("circle_canny_high", 150),
        use_adaptive=kwargs.get("circle_adaptive_thresh", False),
        edge_dilate=kwargs.get("circle_dilate", 0),
    )
    if contour_result is not None:
        return contour_result

    # Strategy C: Temporal prior
    if prev_center is not None:
        return (int(prev_center[0]), int(prev_center[1]), int(prev_center[2]))

    return None


def find_gauge_center_legacy(image, **kwargs):
    """Original SimpleBlobDetector → HoughCircles method. Kept for backward compat.

    Supports optional circle_* kwargs to override defaults passed from config.
    """
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    h, w = gray.shape[:2]

    params = cv2.SimpleBlobDetector_Params()
    params.filterByColor = True
    params.blobColor = 0
    params.filterByArea = True
    params.minArea = np.pi * (w * 0.05) ** 2
    params.maxArea = np.pi * (w * 0.45) ** 2
    params.filterByCircularity = True
    params.minCircularity = 0.3
    params.filterByConvexity = False
    params.filterByInertia = False

    detector = cv2.SimpleBlobDetector_create(params)
    keypoints = detector.detect(gray)

    if keypoints:
        best = max(keypoints, key=lambda k: k.size)
        cx, cy = int(best.pt[0]), int(best.pt[1])
        radius = int(best.size / 2)
        if radius > 10:
            return cx, cy, radius

    # Use config params if provided, otherwise legacy defaults
    dp_val = float(kwargs.get("circle_hough_dp", 1))
    p1_val = float(kwargs.get("circle_hough_param1", 100))
    p2_val = float(kwargs.get("circle_hough_param2", 50))
    min_r = float(kwargs.get("circle_min_radius_ratio", 0.05))
    max_r = float(kwargs.get("circle_max_radius_ratio", 0.45))
    min_d = float(kwargs.get("circle_min_dist_ratio", 0.3))

    blurred = cv2.GaussianBlur(gray, (9, 9), 2)
    circles = cv2.HoughCircles(
        blurred,
        cv2.HOUGH_GRADIENT,
        dp=dp_val,
        minDist=h * min_d,
        param1=p1_val,
        param2=p2_val,
        minRadius=int(w * min_r),
        maxRadius=int(w * max_r),
    )
    if circles is not None:
        c = circles[0][0]
        return int(c[0]), int(c[1]), int(c[2])

    return None
