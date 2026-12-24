"""CineGlass 23-stage computational optical engine golden reference (Stage 3).

Covers the full mathematical pipeline from ``PLAN.md`` Section 4.2 on a
lightweight synthetic frame (linear RGB + ground-truth metric depth):

  Group A - Depth & focus
    1-2. Metric distance baseline + 3x3 tiled depth (synthetic ground truth here)
    3.   Huber IRLS affine tile alignment  d_aligned = a * d_tile + b  (delta=0.05)
    4.   Separable 2D raised-cosine seam removal
    5.   High-frequency contour fusion onto the global metric baseline
    6.   Tap-to-focus median metric focus plane z_f
    7.   Dual-sign chromatic 13x8 RGB PSF atlas baking (49x49 RGBA16Float cells)
    8.   Contour-aligned 5x5 joint-bilateral inverse-depth refinement +
         physically scaled signed CoC (f_eq, N_eq, W_px / 36)
    9.   16x16 tile max-PSF bounding with neighbor dilation
  Group B - Background reconstruction & bokeh
    10.  Pull-Push background hole inpainting
    11.  Smoothed 2x2 structure tensor orientation + anisotropic line steering
    12.  Linear-space background specular extraction
    13.  Mip pyramid base construction
    15.  Radial-rotated PSF gather (448 samples, mip-selected)
    16.  Richardson-Lucy specular deconvolution + full-res RGB bokeh splats
  Group C - Foreground occlusion, defringing & see-through blur
    14.  Discontinuity-only histogram partitioning into <= 4 foreground layers
    17.  MAP silhouette color decomposition (C_obs = a F + (1-a) B) + soft alpha
    18.  Foreground specular preparation
    19.  Far-to-near see-through foreground gather (384 samples, premultiplied over)
    20.  Foreground specular bokeh splatting
  Group D - Optical finishing
    21.  cos^4(theta) + aperture-coupled mechanical vignetting + glass tint
    22.  Angular veiling glare
    23.  Brown-Conrady distortion LUT + bicubic (Catmull-Rom) warp

The module is pure NumPy/SciPy and is the golden reference for the Stage 5-6
Metal kernels. Run ``python ref_optical_23.py`` to render the 4-panel demo to
``build/stage3_charts/optical_23_demo.png``.
"""

from __future__ import annotations

import argparse
import math
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Mapping, Sequence

import numpy as np
from scipy.ndimage import (
    binary_dilation,
    distance_transform_edt,
    gaussian_filter,
    gaussian_laplace,
    map_coordinates,
    maximum_filter,
    median_filter,
)

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import render_psf_chart as psfmod  # noqa: E402
from render_psf_chart import (  # noqa: E402
    ATLAS_CELL_SIZE,
    ATLAS_COLS,
    ATLAS_ROWS,
    CHART_DIR,
    LENS_ROSTER,
    bake_psf_atlas,
    center_bokeh_size_table,
    equivalent_aperture,
    load_lens,
    signed_coc_px,
    signed_coc_mm,
)

LUMA_REC709 = np.array([0.2126, 0.7152, 0.0722], dtype=np.float64)


# ---------------------------------------------------------------------------
# Synthetic scene (Stages 1-2 ground truth: linear RGB + metric depth)
# ---------------------------------------------------------------------------


@dataclass
class SyntheticScene:
    name: str
    width_px: int
    height_px: int
    lens_id: str
    linear_rgb: np.ndarray        # (H, W, 3) scene-linear radiance
    depth_m: np.ndarray           # (H, W) ground-truth metric depth (meters)
    focus_xy: tuple[int, int]     # (x, y) tap-to-focus coordinate
    foreground_mask: np.ndarray   # (H, W) bool: all foreground layers (CoC < 0)
    background_mask: np.ndarray   # (H, W) bool
    layer_depths: dict[str, float] = field(default_factory=dict)
    emitter_points: list[dict[str, Any]] = field(default_factory=list)


def make_synthetic_optical_scene(
    width: int = 384, height: int = 288, lens_id: str = "hc_150_f32"
) -> SyntheticScene:
    """Lightweight synthetic test frame with sharp foreground + background detail.

    * Background (8 m, slight tilt): dusk gradient, a bright straight diagonal
      neon line, a thinner teal companion line, and 8 small specular point lights.
    * Mid foreground (1.55 m): a brass ring (annulus) on the left.
    * Foreground (1.15 m): an amber lantern with a bright specular core.
    * Nearest foreground (0.82 m): a dark branch with leaves bottom-right.
    Focus tap lands on the brass ring (1.55 m) so the background and the two
    closer foreground depths both defocus with opposite CoC signs.
    """
    w, h = int(width), int(height)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    xn = xx / max(w - 1, 1)
    yn = yy / max(h - 1, 1)

    # --- Background: metric wall with gentle tilt ---------------------------
    bg_depth = 8.0 + 0.55 * (xn - 0.5) - 0.35 * (yn - 0.5)
    depth = bg_depth.copy()

    t = yn[..., None]
    top = np.array([0.012, 0.028, 0.065])
    bottom = np.array([0.095, 0.048, 0.026])
    rgb = top * (1.0 - t) + bottom * t
    rgb += np.exp(-(((yn - 0.60) / 0.17) ** 2))[..., None] * np.array([0.085, 0.046, 0.024])

    # Diagonal neon line (warm white) from lower-left to upper-right
    p0 = np.array([0.04 * w, 0.78 * h])
    p1 = np.array([0.96 * w, 0.12 * h])
    dvec = p1 - p0
    length = float(np.hypot(*dvec))
    udir = dvec / length
    nvec = np.array([-udir[1], udir[0]])
    relx = xx - p0[0]
    rely = yy - p0[1]
    along = relx * udir[0] + rely * udir[1]
    perp = relx * nvec[0] + rely * nvec[1]
    seg = np.clip(np.minimum(along, length - along) / 3.0 + 0.5, 0.0, 1.0)
    line_w = max(0.0065 * w, 1.1)
    line = np.exp(-((perp / line_w) ** 2)) * seg
    rgb += line[..., None] * np.array([1.65, 1.28, 0.88]) * 1.35
    line2 = np.exp(-(((perp - 0.045 * h) / (line_w * 0.42)) ** 2)) * seg
    rgb += line2[..., None] * np.array([0.16, 0.58, 0.80]) * 0.9

    # Background specular point lights (small crisp emitters)
    emitter_points: list[dict[str, Any]] = []
    bg_lights = [
        (0.19, 0.20, 2.1, (13.0, 8.2, 3.8)),
        (0.38, 0.25, 1.9, (3.6, 9.5, 15.0)),
        (0.49, 0.16, 1.9, (15.0, 14.0, 12.0)),
        (0.57, 0.40, 2.1, (13.0, 2.8, 6.4)),
        (0.15, 0.42, 1.8, (2.8, 11.0, 8.4)),
        (0.42, 0.50, 2.0, (8.5, 6.0, 15.0)),
        (0.87, 0.27, 2.3, (16.0, 10.5, 5.0)),
        (0.80, 0.13, 1.8, (4.5, 11.0, 13.5)),
    ]
    for fx, fy, rad, col in bg_lights:
        cx, cy = fx * w, fy * h
        d2 = (xx - cx) ** 2 + (yy - cy) ** 2
        spot = np.exp(-(d2 / (rad**2)) * 1.1) + 0.035 * np.exp(-d2 / ((rad * 2.6) ** 2))
        rgb += spot[..., None] * np.asarray(col)
        emitter_points.append({"x": cx, "y": cy, "layer": "background", "rgb": col})

    def _smooth_inside(sdf: np.ndarray, aa: float = 1.2) -> np.ndarray:
        return np.clip(0.5 - sdf / aa, 0.0, 1.0)

    # --- Foreground layer 3 (farthest fg, z = 1.55 m): brass ring -----------
    ring_c = np.array([0.225 * w, 0.43 * h])
    r_outer = 0.175 * h
    r_inner = 0.132 * h
    rr = np.hypot(xx - ring_c[0], yy - ring_c[1])
    ring_cov = _smooth_inside(np.maximum(rr - r_outer, r_inner - rr), aa=1.3)
    shade = np.clip(1.15 - 0.55 * ((xx - ring_c[0]) + (yy - ring_c[1])) / (2 * r_outer) + 0.25 * np.sin((rr - r_inner) / (r_outer - r_inner) * math.pi), 0.25, 1.6)
    ring_col = np.stack([0.52 * shade, 0.31 * shade, 0.095 * shade], axis=-1)
    # bright warm rim highlight on the upper-left arc
    ang = np.arctan2(yy - ring_c[1], xx - ring_c[0])
    arc = np.exp(-((np.angle(np.exp(1j * (ang + 2.35)))) / 0.55) ** 2) * np.exp(-(((rr - (r_outer - 1.5)) / 3.0) ** 2))
    ring_col += arc[..., None] * np.array([2.2, 1.6, 0.8])
    rgb = rgb * (1.0 - ring_cov[..., None]) + ring_col * ring_cov[..., None]
    ring_mask = ring_cov > 0.5
    depth = np.where(ring_mask, 1.55, depth)

    # --- Foreground layer 2 (z = 1.15 m): amber lantern ---------------------
    lant_c = np.array([0.675 * w, 0.45 * h])
    lant_r = 0.105 * h
    ry = (yy - lant_c[1]) / lant_r
    rx = (xx - lant_c[0]) / lant_r
    lr = np.hypot(rx, ry)
    lant_cov = _smooth_inside((lr - 1.0) * lant_r, aa=1.2)
    # handle (thin dark arc above lantern)
    handle_r = np.hypot(xx - lant_c[0], yy - (lant_c[1] - lant_r * 0.15))
    handle_cov = np.exp(-(((handle_r - lant_r * 0.82) / max(0.008 * w, 1.5)) ** 2)) * (yy < lant_c[1] - lant_r * 0.3) * (np.abs(xx - lant_c[0]) < lant_r * 0.30)
    handle_cov = np.clip(handle_cov, 0.0, 1.0)
    # glass body: radial glow + vertical ribs
    core = np.exp(-((lr / 0.62) ** 2) * 1.6)
    ribs = 0.82 + 0.18 * np.cos(rx * math.pi * 3.0)
    body = np.stack(
        [
            0.20 + 1.15 * core * ribs,
            0.055 + 0.44 * core * ribs,
            0.015 + 0.10 * core * ribs,
        ],
        axis=-1,
    )
    body = body * (0.65 + 0.35 * np.clip(1.0 - (ry + 1.0) * 0.35, 0.0, 1.0))[..., None]
    cap_cov = _smooth_inside(np.maximum(np.abs(xx - lant_c[0]) - lant_r * 0.34, np.abs(yy - (lant_c[1] - lant_r * 0.98)) - lant_r * 0.10), aa=1.0)
    rgb = rgb * (1.0 - lant_cov[..., None]) + body * lant_cov[..., None]
    rgb = rgb * (1.0 - 0.9 * cap_cov[..., None]) + np.array([0.035, 0.022, 0.012]) * 0.9 * cap_cov[..., None]
    rgb = rgb * (1.0 - 0.85 * handle_cov[..., None]) + np.array([0.045, 0.028, 0.015]) * 0.85 * handle_cov[..., None]
    # crisp specular core inside the lantern (foreground point highlight)
    spec_d2 = (xx - (lant_c[0] - 0.012 * w)) ** 2 + (yy - (lant_c[1] - 0.012 * h)) ** 2
    spec_rad = max(0.010 * w, 1.7)
    rgb += np.exp(-spec_d2 / (spec_rad**2) * 1.2)[..., None] * np.array([14.0, 10.0, 4.6])
    emitter_points.append({"x": float(lant_c[0] - 0.012 * w), "y": float(lant_c[1] - 0.012 * h), "layer": "lantern", "rgb": (12.0, 8.6, 4.0)})
    lant_mask = (lant_cov > 0.5) | (cap_cov > 0.5)
    depth = np.where(lant_mask, 1.15, depth)

    # --- Foreground layer 1 (nearest, z = 0.82 m): dark branch + leaves -----
    b0 = np.array([0.99 * w, 1.02 * h])
    b1 = np.array([0.63 * w, 0.60 * h])
    bd = b1 - b0
    blen = float(np.hypot(*bd))
    bu = bd / blen
    bn = np.array([-bu[1], bu[0]])
    # gentle bend
    s = np.clip(((xx - b0[0]) * bu[0] + (yy - b0[1]) * bu[1]) / blen, 0.0, 1.0)
    bend = np.sin(s * math.pi) * 0.035 * w
    px = xx - (b0[0] + bd[0] * s + bn[0] * bend)
    py = yy - (b0[1] + bd[1] * s + bn[1] * bend)
    dist_branch = np.hypot(px, py)
    branch_halfw = (0.0085 * w) * (1.15 - 0.55 * s)
    branch_cov = _smooth_inside((dist_branch - branch_halfw) * 1.0, aa=1.2)
    # leaves: two ellipses near the tip
    leaf_cov = np.zeros((h, w))
    leaf_col_mix = np.zeros((h, w, 3))
    leaf_specs = [
        (0.66 * w, 0.555 * h, 0.070 * w, 0.026 * w, -0.55),
        (0.585 * w, 0.655 * h, 0.062 * w, 0.024 * w, 0.75),
        (0.745 * w, 0.70 * h, 0.055 * w, 0.021 * w, -0.95),
    ]
    for lx, ly, la, lb, rot in leaf_specs:
        dx = xx - lx
        dy = yy - ly
        u = dx * math.cos(rot) + dy * math.sin(rot)
        v = -dx * math.sin(rot) + dy * math.cos(rot)
        el = np.sqrt((u / la) ** 2 + (v / lb) ** 2)
        cov = _smooth_inside((el - 1.0) * min(la, lb), aa=1.2)
        vein = 0.75 + 0.25 * np.exp(-((v / (lb * 0.18)) ** 2))
        col = np.stack([0.028 * vein, 0.052 * vein, 0.022 * vein], axis=-1) * (0.8 + 0.4 * (1.0 - np.clip(u / la * 0.5 + 0.5, 0, 1)))[..., None]
        leaf_cov = np.maximum(leaf_cov, cov)
        leaf_col_mix = leaf_col_mix * (1 - cov[..., None]) + col * cov[..., None]
    branch_col = np.stack([0.034 * np.ones((h, w)), 0.024 * np.ones((h, w)), 0.014 * np.ones((h, w))], axis=-1)
    branch_col = branch_col * (0.7 + 0.55 * np.exp(-(((px + bn[0] * 0) / (branch_halfw + 1e-6)) ** 2) * 2.0))[..., None]
    # warm rim lit from lantern side
    rim = np.exp(-(((dist_branch - branch_halfw * 0.82) / (branch_halfw * 0.24 + 1e-6)) ** 2)) * np.clip((xx - 0.45 * w) / (0.25 * w), 0, 1)
    branch_col += rim[..., None] * np.array([0.22, 0.11, 0.035])
    rgb = rgb * (1.0 - branch_cov[..., None]) + branch_col * branch_cov[..., None]
    rgb = rgb * (1.0 - leaf_cov[..., None]) + leaf_col_mix * leaf_cov[..., None]
    branch_mask = (branch_cov > 0.5) | (leaf_cov > 0.5)
    depth = np.where(branch_mask, 0.82, depth)

    # Focus tap on top of the brass ring (depth 1.55 m)
    focus_xy = (int(round(ring_c[0])), int(round(ring_c[1] - 0.5 * (r_outer + r_inner))))

    foreground_mask = depth < 4.0
    background_mask = ~foreground_mask
    return SyntheticScene(
        name="synthetic_still_life",
        width_px=w,
        height_px=h,
        lens_id=lens_id,
        linear_rgb=np.maximum(rgb, 0.0).astype(np.float64),
        depth_m=depth.astype(np.float64),
        focus_xy=focus_xy,
        foreground_mask=foreground_mask,
        background_mask=background_mask,
        layer_depths={"branch": 0.82, "lantern": 1.15, "ring": 1.55, "background": 8.0},
        emitter_points=emitter_points,
    )


# ---------------------------------------------------------------------------
# Stage 3: Huber IRLS affine tile alignment
# ---------------------------------------------------------------------------


def huber_irls_affine(
    d_tile: np.ndarray,
    d_global: np.ndarray,
    delta: float = 0.05,
    max_iter: int = 40,
    tol: float = 1e-10,
    min_r2: float = 0.6,
) -> dict[str, Any]:
    """Robust affine alignment ``d_aligned = a * d_tile + b`` (PLAN Stage 3).

    Solves weighted least squares with Huber weights (threshold ``delta`` in
    meters) by iteratively reweighted least squares. Tiles with non-positive
    scale, insufficient variance, or robust R^2 < ``min_r2`` fall back to
    ``(a=1, b=0)`` with ``valid=False``.
    """
    x = np.asarray(d_tile, dtype=np.float64).ravel()
    y = np.asarray(d_global, dtype=np.float64).ravel()
    if x.size != y.size or x.size < 4:
        raise ValueError("d_tile and d_global must be equally sized with at least 4 samples")
    finite = np.isfinite(x) & np.isfinite(y)
    w_base = finite.astype(np.float64)
    if float(w_base.sum()) < 4.0:
        return {"a": 1.0, "b": 0.0, "r2": 0.0, "inlier_rmse": float("inf"), "iterations": 0, "valid": False, "weights": w_base.reshape(np.asarray(d_tile).shape)}
    xf = np.where(finite, x, 0.0)
    yf = np.where(finite, y, 0.0)
    var_x = float(np.var(x[finite]))
    if var_x < 1e-12:
        return {"a": 1.0, "b": 0.0, "r2": 0.0, "inlier_rmse": float("inf"), "iterations": 0, "valid": False, "weights": w_base.reshape(np.asarray(d_tile).shape)}

    # Initial least-squares fit
    w = w_base.copy()
    sw = float(w.sum())
    xm = float((w * xf).sum() / sw)
    ym = float((w * yf).sum() / sw)
    a = float((w * (xf - xm) * (yf - ym)).sum() / max((w * (xf - xm) ** 2).sum(), 1e-15))
    b = ym - a * xm
    iters = 0
    weights = w
    for iters in range(1, max_iter + 1):
        r = yf - (a * xf + b)
        abs_r = np.abs(r)
        huber = np.where(abs_r <= delta, 1.0, delta / np.maximum(abs_r, 1e-12))
        w_new = w_base * huber
        sw = float(w_new.sum())
        if sw < 4.0:
            break
        xm = float((w_new * xf).sum() / sw)
        ym = float((w_new * yf).sum() / sw)
        denom = float((w_new * (xf - xm) ** 2).sum())
        if denom < 1e-15:
            break
        a_new = float((w_new * (xf - xm) * (yf - ym)).sum() / denom)
        b_new = ym - a_new * xm
        delta_a = abs(a_new - a)
        delta_b = abs(b_new - b)
        a, b = a_new, b_new
        weights = w_new
        if delta_a < tol and delta_b < tol:
            break
    r = yf - (a * xf + b)
    abs_r = np.abs(r)
    huber = np.where(abs_r <= delta, 1.0, delta / np.maximum(abs_r, 1e-12))
    w_rob = w_base * huber
    sw = max(float(w_rob.sum()), 1e-12)
    ym = float((w_rob * yf).sum() / sw)
    ss_res = float((w_rob * r * r).sum())
    ss_tot = float((w_rob * (yf - ym) ** 2).sum())
    r2 = 1.0 - ss_res / max(ss_tot, 1e-15)
    inliers = finite & (abs_r <= max(delta * 2.0, 1e-6))
    inlier_rmse = float(np.sqrt(np.mean(r[inliers] ** 2))) if np.any(inliers) else float("inf")
    valid = bool(a > 0.0 and r2 >= min_r2)
    if not valid:
        a, b = 1.0, 0.0
    out_weights = w_rob
    return {
        "a": float(a),
        "b": float(b),
        "r2": float(r2),
        "inlier_rmse": inlier_rmse,
        "iterations": int(iters),
        "valid": valid,
        "weights": out_weights.reshape(np.asarray(d_tile).shape),
    }


def align_depth_tile(
    d_tile: np.ndarray, d_global: np.ndarray, delta: float = 0.05, min_r2: float = 0.6
) -> tuple[np.ndarray, dict[str, Any]]:
    """Apply Huber IRLS alignment; invalid tiles fall back to D_global."""
    result = huber_irls_affine(d_tile, d_global, delta=delta, min_r2=min_r2)
    if result["valid"]:
        aligned = result["a"] * np.asarray(d_tile, dtype=np.float64) + result["b"]
    else:
        aligned = np.asarray(d_global, dtype=np.float64).copy()
    return aligned, result


# ---------------------------------------------------------------------------
# Stage 4: raised-cosine seam removal
# ---------------------------------------------------------------------------


def raised_cosine_ramp(n: int, up: bool = True) -> np.ndarray:
    """Half-cosine ramp 0 -> 1 (``up=True``) or 1 -> 0 over ``n`` samples."""
    if n <= 0:
        return np.zeros(0, dtype=np.float64)
    t = (np.arange(n, dtype=np.float64) + 0.5) / float(n)
    ramp = 0.5 - 0.5 * np.cos(math.pi * t)
    return ramp if up else ramp[::-1]


def _tile_window(shape: tuple[int, int], overlap: int, taper: Sequence[bool]) -> np.ndarray:
    """Separable 2D raised-cosine weight for one tile (taper = top,left,bottom,right)."""
    h, w = shape
    ov_h = int(min(overlap, max(h // 2, 1)))
    ov_w = int(min(overlap, max(w // 2, 1)))
    wy = np.ones(h, dtype=np.float64)
    wx = np.ones(w, dtype=np.float64)
    top, left, bottom, right = (bool(t) for t in taper)
    if top:
        wy[:ov_h] *= raised_cosine_ramp(ov_h, up=True)
    if bottom:
        wy[h - ov_h :] *= raised_cosine_ramp(ov_h, up=False)
    if left:
        wx[:ov_w] *= raised_cosine_ramp(ov_w, up=True)
    if right:
        wx[w - ov_w :] *= raised_cosine_ramp(ov_w, up=False)
    return wy[:, None] * wx[None, :]


def raised_cosine_blend(
    tiles: Sequence[Mapping[str, Any]],
    canvas_shape: tuple[int, int],
    overlap: int,
) -> np.ndarray:
    """Composite aligned tiles with separable 2D raised-cosine weights.

    Each tile: ``{"array": (h, w[, c]), "y0": int, "x0": int, "taper": (t,l,b,r)}``.
    ``taper`` defaults to (True, True, True, True); disable taper on sides that
    touch the global canvas boundary. Output is normalized by the weight sum, so
    identical tiles composite to the identical field (zero seam jump).
    """
    h_c, w_c = int(canvas_shape[0]), int(canvas_shape[1])
    first = np.asarray(tiles[0]["array"])
    channels = (first.shape[2],) if first.ndim == 3 else ()
    shape_c = (h_c, w_c) + channels
    acc = np.zeros(shape_c, dtype=np.float64)
    wsum = np.zeros((h_c, w_c), dtype=np.float64)
    for tile in tiles:
        arr = np.asarray(tile["array"], dtype=np.float64)
        if arr.ndim == 2 and channels:
            arr = arr[..., None]
        th, tw = arr.shape[:2]
        y0 = int(tile.get("y0", 0))
        x0 = int(tile.get("x0", 0))
        taper = tile.get("taper", (True, True, True, True))
        win = _tile_window((th, tw), overlap, taper)
        ys = slice(max(y0, 0), min(y0 + th, h_c))
        xs = slice(max(x0, 0), min(x0 + tw, w_c))
        ty0 = ys.start - y0
        tx0 = xs.start - x0
        ty1 = ty0 + (ys.stop - ys.start)
        tx1 = tx0 + (xs.stop - xs.start)
        w_part = win[ty0:ty1, tx0:tx1]
        if channels:
            acc[ys, xs] += arr[ty0:ty1, tx0:tx1] * w_part[..., None]
        else:
            acc[ys, xs] += arr[ty0:ty1, tx0:tx1] * w_part
        wsum[ys, xs] += w_part
    wsum = np.maximum(wsum, 1e-12)
    if channels:
        return acc / wsum[..., None]
    return acc / wsum


# ---------------------------------------------------------------------------
# Stage 5: high-frequency contour fusion
# ---------------------------------------------------------------------------


def high_freq_contour_fusion(
    d_tiled: np.ndarray, d_global_up: np.ndarray, sigma_px: float = 10.0
) -> np.ndarray:
    """Add only high-frequency tile residual onto the metric global baseline.

    ``delta = d_tiled - d_global_up``; ``delta_low = G_sigma * delta``;
    ``D_fused = d_global_up + (delta - delta_low)``.
    """
    tiled = np.asarray(d_tiled, dtype=np.float64)
    base = np.asarray(d_global_up, dtype=np.float64)
    delta = tiled - base
    delta_low = gaussian_filter(delta, sigma=float(max(sigma_px, 0.5)), mode="nearest")
    return base + (delta - delta_low)


# ---------------------------------------------------------------------------
# Stage 6: focus plane
# ---------------------------------------------------------------------------


def median_focus_distance(
    depth_m: np.ndarray, x: int, y: int, radius: int = 3
) -> float:
    """Median metric depth in a (2r+1) window around the tap coordinate."""
    depth = np.asarray(depth_m, dtype=np.float64)
    h, w = depth.shape[:2]
    x = int(np.clip(x, 0, w - 1))
    y = int(np.clip(y, 0, h - 1))
    r = int(max(radius, 0))
    patch = depth[max(y - r, 0) : min(y + r + 1, h), max(x - r, 0) : min(x + r + 1, w)]
    vals = patch[np.isfinite(patch) & (patch > 0)]
    if vals.size == 0:
        raise ValueError("no valid depth samples around focus coordinate")
    return float(np.median(vals))


# ---------------------------------------------------------------------------
# Stage 7: dual-sign atlases (wrapper around render_psf_chart)
# ---------------------------------------------------------------------------


def bake_dual_sign_atlases(
    lens: str | Path | Mapping[str, Any],
    aperture: float | None = None,
    cell_size: int = ATLAS_CELL_SIZE,
    cols: int = ATLAS_COLS,
    rows: int = ATLAS_ROWS,
    pupil_samples: int | None = None,
) -> dict[str, np.ndarray]:
    """Bake both Stage 7 atlases: ``front`` (CoC < 0) and ``rear`` (CoC > 0)."""
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    n = pupil_samples if pupil_samples is not None else max(96, int(cell_size * 2.4))
    return {
        "front": bake_psf_atlas(prof, "front", cell_size=cell_size, cols=cols, rows=rows, aperture=aperture, pupil_samples=n),
        "rear": bake_psf_atlas(prof, "rear", cell_size=cell_size, cols=cols, rows=rows, aperture=aperture, pupil_samples=n),
    }


# ---------------------------------------------------------------------------
# Stage 8: joint bilateral inverse-depth refinement + signed CoC
# ---------------------------------------------------------------------------


def guided_refine_inverse_depth(
    inv_depth: np.ndarray,
    guide_luma: np.ndarray,
    radius: int = 2,
    sigma_range: float = 0.25,
    eps: float = 1e-4,
) -> np.ndarray:
    """5x5 (radius=2) joint bilateral filter on inverse depth guided by luma.

    ``out(p) = sum_q ws(p,q) wr(|L(p)-L(q)|) inv(q) / sum_q ws wr`` with
    ``ws = exp(-|p-q|^2 / (2 * (radius/1.5)^2))`` and
    ``wr = exp(-dL^2 / (2 sigma_range^2))``. Preserves depth discontinuities
    that coincide with luminance edges while smoothing flat, noisy regions.
    """
    inv = np.asarray(inv_depth, dtype=np.float64)
    guide = np.asarray(guide_luma, dtype=np.float64)
    if inv.shape != guide.shape:
        raise ValueError("inv_depth and guide_luma must share shape")
    h, w = inv.shape
    r = int(max(radius, 0))
    if r == 0:
        return inv.copy()
    sigma_s = max(r / 1.5, 1e-3)
    sigma_r = max(float(sigma_range), 1e-6)
    acc = np.zeros_like(inv)
    wsum = np.zeros_like(inv)
    gp = np.pad(guide, r, mode="edge")
    ip = np.pad(inv, r, mode="edge")
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1):
            ws = math.exp(-(dx * dx + dy * dy) / (2.0 * sigma_s * sigma_s))
            gq = gp[r + dy : r + dy + h, r + dx : r + dx + w]
            iq = ip[r + dy : r + dy + h, r + dx : r + dx + w]
            dl = gq - guide
            wr = np.exp(-(dl * dl) / (2.0 * sigma_r * sigma_r))
            wgt = ws * wr
            acc += wgt * iq
            wsum += wgt
    return acc / np.maximum(wsum, eps)


def compute_signed_coc_px(
    depth_m: np.ndarray,
    z_focus_m: float,
    lens: str | Path | Mapping[str, Any],
    width_px: float,
    aperture: float | None = None,
) -> np.ndarray:
    """Stage 8 signed CoC diameter in pixels (vectorized over depth)."""
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    f = float(prof["equivalentFocalLength35mm"])
    n_eq = equivalent_aperture(prof, aperture)
    zf_mm = float(z_focus_m) * 1000.0
    if zf_mm <= f:
        raise ValueError("focus distance must exceed the equivalent focal length")
    depth = np.asarray(depth_m, dtype=np.float64)
    z_mm = depth * 1000.0
    z_safe = np.where(np.isfinite(z_mm) & (z_mm > 1e-6), z_mm, 1e12)
    ratio = (z_safe - zf_mm) / z_safe
    coc_mm = (f * f) / (n_eq * (zf_mm - f)) * ratio
    return coc_mm * float(width_px) / 36.0


def refine_coc_map(
    rgb_linear: np.ndarray,
    depth_m: np.ndarray,
    z_focus_m: float,
    lens: str | Path | Mapping[str, Any],
    width_px: float,
    aperture: float | None = None,
    guide_sigma: float = 0.22,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Refine inverse depth with a luma-guided 5x5 bilateral filter, then CoC.

    Returns ``(coc_px_signed, inv_depth_refined, depth_refined)``.
    """
    depth = np.maximum(np.asarray(depth_m, dtype=np.float64), 1e-3)
    inv = 1.0 / depth
    luma = np.maximum(np.asarray(rgb_linear, dtype=np.float64), 0.0) @ LUMA_REC709
    scale = float(np.percentile(luma, 70.0))
    guide = np.clip(luma / max(scale, 1e-3), 0.0, 4.0)
    inv_ref = guided_refine_inverse_depth(inv, guide, radius=2, sigma_range=guide_sigma)
    inv_ref = np.maximum(inv_ref, 1e-4)
    depth_ref = 1.0 / inv_ref
    coc = compute_signed_coc_px(depth_ref, z_focus_m, lens, width_px, aperture=aperture)
    return coc, inv_ref, depth_ref


# ---------------------------------------------------------------------------
# Stage 9: 16x16 tile max-PSF bounding & dilation
# ---------------------------------------------------------------------------


def tile_max_psf_bounds(
    coc_px: np.ndarray, tile: int = 16, dilate: int = 1
) -> dict[str, Any]:
    """Per-16x16-tile max background/foreground PSF radius, dilated over neighbors.

    Background radius = max positive CoC diameter / 2; foreground radius =
    max |negative CoC| diameter / 2. Tile grids are expanded back to per-pixel
    maps for gather/splat loop bounds.
    """
    coc = np.asarray(coc_px, dtype=np.float64)
    h, w = coc.shape
    tile = int(max(tile, 1))
    th = (h + tile - 1) // tile
    tw = (w + tile - 1) // tile
    bg = np.zeros((th, tw), dtype=np.float64)
    fg = np.zeros((th, tw), dtype=np.float64)
    bg_diam = np.maximum(coc, 0.0)
    fg_diam = np.maximum(-coc, 0.0)
    for ty in range(th):
        for tx in range(tw):
            ys = slice(ty * tile, min((ty + 1) * tile, h))
            xs = slice(tx * tile, min((tx + 1) * tile, w))
            bg[ty, tx] = float(bg_diam[ys, xs].max()) * 0.5
            fg[ty, tx] = float(fg_diam[ys, xs].max()) * 0.5
    d = int(max(dilate, 0))
    if d > 0:
        bg_dil = maximum_filter(bg, size=2 * d + 1, mode="nearest")
        fg_dil = maximum_filter(fg, size=2 * d + 1, mode="nearest")
    else:
        bg_dil, fg_dil = bg.copy(), fg.copy()
    bg_px = np.repeat(np.repeat(bg_dil, tile, axis=0), tile, axis=1)[:h, :w]
    fg_px = np.repeat(np.repeat(fg_dil, tile, axis=0), tile, axis=1)[:h, :w]
    return {
        "tile": tile,
        "bg_radius_tiles": bg,
        "fg_radius_tiles": fg,
        "bg_radius_tiles_dilated": bg_dil,
        "fg_radius_tiles_dilated": fg_dil,
        "bg_radius_px": bg_px,
        "fg_radius_px": fg_px,
    }


# ---------------------------------------------------------------------------
# Stages 10 & 11: Pull-Push background inpainting + structure tensor
# ---------------------------------------------------------------------------


def structure_tensor(
    luma: np.ndarray, sigma: float = 1.5, integration_sigma: float = 2.0
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Smoothed 2x2 structure tensor J = G * (grad I grad I^T)."""
    img = gaussian_filter(np.asarray(luma, dtype=np.float64), sigma=float(sigma), mode="nearest")
    gy, gx = np.gradient(img)
    jxx = gaussian_filter(gx * gx, sigma=float(integration_sigma), mode="nearest")
    jxy = gaussian_filter(gx * gy, sigma=float(integration_sigma), mode="nearest")
    jyy = gaussian_filter(gy * gy, sigma=float(integration_sigma), mode="nearest")
    return jxx, jxy, jyy


def tensor_orientation(
    jxx: np.ndarray, jxy: np.ndarray, jyy: np.ndarray
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Eigen-decomposition of the 2x2 structure tensor.

    Returns ``(tx, ty, nx, ny, coherence)`` where ``(nx, ny)`` is the dominant
    gradient (line normal) direction, ``(tx, ty) = (-ny, nx)`` is the tangent
    along the line, and ``coherence = (l1 - l2) / (l1 + l2 + eps)``.
    """
    trace = jxx + jyy
    diff = jxx - jyy
    root = np.sqrt(diff * diff + 4.0 * jxy * jxy)
    lam1 = 0.5 * (trace + root)
    lam2 = 0.5 * (trace - root)
    # Dominant eigenvector (cos 2t, sin 2t) proportional to (diff, 2 jxy)
    phi = 0.5 * np.arctan2(2.0 * jxy, diff)
    nx = np.cos(phi)
    ny = np.sin(phi)
    tx = -ny
    ty = nx
    coherence = (lam1 - lam2) / (lam1 + lam2 + 1e-9)
    return tx, ty, nx, ny, coherence


def _downsample_2x2(arr: np.ndarray) -> np.ndarray:
    h, w = arr.shape[:2]
    h2, w2 = (h + 1) // 2, (w + 1) // 2
    pad_h, pad_w = h2 * 2 - h, w2 * 2 - w
    if arr.ndim == 3:
        padded = np.pad(arr, ((0, pad_h), (0, pad_w), (0, 0)), mode="edge")
        return padded.reshape(h2, 2, w2, 2, arr.shape[2]).mean(axis=(1, 3))
    padded = np.pad(arr, ((0, pad_h), (0, pad_w)), mode="edge")
    return padded.reshape(h2, 2, w2, 2).mean(axis=(1, 3))


def _upsample_bilinear(arr: np.ndarray, out_h: int, out_w: int) -> np.ndarray:
    h, w = arr.shape[:2]
    if (h, w) == (out_h, out_w):
        return arr.copy()
    yc = (np.arange(out_h, dtype=np.float64) + 0.5) * (h / float(out_h)) - 0.5
    xc = (np.arange(out_w, dtype=np.float64) + 0.5) * (w / float(out_w)) - 0.5
    yy, xx = np.meshgrid(yc, xc, indexing="ij")
    if arr.ndim == 3:
        out = np.empty((out_h, out_w, arr.shape[2]), dtype=np.float64)
        for c in range(arr.shape[2]):
            out[..., c] = map_coordinates(arr[..., c], [yy, xx], order=1, mode="nearest")
        return out
    return map_coordinates(arr, [yy, xx], order=1, mode="nearest")


def pull_push_fill(image: np.ndarray, weight: np.ndarray, min_size: int = 6, max_levels: int = 10) -> np.ndarray:
    """Multi-resolution Pull-Push normalized-convolution hole filling."""
    img = np.asarray(image, dtype=np.float64)
    one_channel = img.ndim == 2
    if one_channel:
        img = img[..., None]
    w = np.clip(np.asarray(weight, dtype=np.float64), 0.0, 1.0)
    if w.shape != img.shape[:2]:
        raise ValueError("weight must match image spatial shape")
    colors: list[np.ndarray] = []
    weights: list[np.ndarray] = []
    c_cur = img * w[..., None]
    w_cur = w.copy()
    colors.append(img.copy())  # known color at this level (valid pixels)
    weights.append(w.copy())
    # Push (downsample premultiplied averages & coverage)
    premul = c_cur
    cov = w_cur
    for _ in range(max_levels):
        h, wd = cov.shape
        if min(h, wd) <= min_size:
            break
        premul_d = _downsample_2x2(premul)
        cov_d = np.clip(_downsample_2x2(cov), 0.0, 1.0)
        colors_d = _downsample_2x2(img) if cov_d.shape == (1, 1) else None  # unused placeholder
        # Normalized color: average of premultiplied values weighted by coverage
        # premul at level 0 = img * w; its 2x2 box mean divided by coverage gives
        # the weighted average color.
        with np.errstate(invalid="ignore", divide="ignore"):
            avg_d = premul_d / np.maximum(cov_d[..., None], 1e-8)
        avg_d = np.where(cov_d[..., None] > 1e-8, avg_d, 0.0)
        colors.append(avg_d)
        weights.append(cov_d)
        premul, cov = premul_d, cov_d

    # Normalize the coarsest level (fill remaining holes with nearest valid mean)
    cur = colors[-1].copy()
    cov_top = weights[-1]
    hole_top = cov_top <= 1e-8
    if np.any(hole_top):
        valid_mean = colors[-1][~hole_top].mean(axis=0) if np.any(~hole_top) else np.zeros(colors[-1].shape[-1])
        cur[hole_top] = valid_mean

    # Pull: blend known colors with bilinearly upsampled coarse fill
    for level in range(len(colors) - 2, -1, -1):
        known = colors[level]
        cov_l = weights[level]
        h_l, w_l = cov_l.shape
        up = _upsample_bilinear(cur, h_l, w_l)
        alpha = cov_l[..., None]
        # At level 0, alpha is 0 or 1; at coarser levels it is fractional coverage.
        cur = known * alpha + up * (1.0 - alpha)
    out = cur
    return out[..., 0] if one_channel else out


def _fill_tensor_into_holes(
    jxx: np.ndarray, jxy: np.ndarray, jyy: np.ndarray, valid: np.ndarray
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Normalized-convolution fill + Gaussian smoothing of a tensor field."""
    v = valid.astype(np.float64)
    sigma = 2.2
    w_blur = gaussian_filter(v, sigma=sigma, mode="nearest")
    out = []
    for comp in (jxx, jxy, jyy):
        num = gaussian_filter(comp * v, sigma=sigma, mode="nearest")
        with np.errstate(invalid="ignore", divide="ignore"):
            filled = num / np.maximum(w_blur, 1e-6)
        if np.any(w_blur < 1e-4):
            filled_pp = pull_push_fill(comp, v)
            filled = np.where(w_blur < 1e-4, filled_pp, filled)
        out.append(filled)
    # Smooth the final orientation field to remove noise-induced sign flips.
    jxx_f = gaussian_filter(out[0], sigma=sigma, mode="nearest")
    jxy_f = gaussian_filter(out[1], sigma=sigma, mode="nearest")
    jyy_f = gaussian_filter(out[2], sigma=sigma, mode="nearest")
    return jxx_f, jxy_f, jyy_f


def inpaint_pull_push(
    rgb: np.ndarray,
    hole_mask: np.ndarray,
    method: str = "structure",
    iterations: int = 48,
    sigma_perp: float = 0.62,
    sigma_iso: float = 5.0,
    tensor_sigma: float = 1.6,
    tensor_integration_sigma: float = 2.2,
) -> dict[str, Any]:
    """Stages 10-11 hole inpainting: Pull-Push + structure-tensor line steering.

    ``method='isotropic'`` runs only the Pull-Push fill. ``method='structure'``
    computes a smoothed 2x2 structure tensor along hole borders, propagates its
    orientation inward, and refines the hole with anisotropic Jacobi updates
    that propagate color along the line tangent (perpendicular to the dominant
    gradient), preserving straight diagonal lines across holes.
    """
    arr = np.asarray(rgb, dtype=np.float64)
    one_channel = arr.ndim == 2
    if one_channel:
        arr = arr[..., None]
    holes = np.asarray(hole_mask, dtype=bool)
    if holes.shape != arr.shape[:2]:
        raise ValueError("hole_mask must match image spatial shape")
    valid = (~holes).astype(np.float64)
    # Full-colour pull-push bridge (used for structure-tensor gradients: it
    # smoothly continues bright lines across the hole).
    base_full = pull_push_fill(arr, valid)
    # Robust, highlight-capped pull-push fill (used as the colour fallback):
    # capping the brightest valid quartile stops thin bright lines or specular
    # rims at the hole border from bleeding a bright "ghost blob" into big
    # holes; structure tracing restores genuine lines that cross the hole.
    if np.any(~holes):
        luma_full = np.maximum(arr, 0.0) @ LUMA_REC709
        cap = float(np.percentile(luma_full[~holes], 70.0))
        scale = np.minimum(1.0, (cap + 1e-6) / np.maximum(luma_full, 1e-6))
        cap_arr = arr * np.where(holes, 1.0, scale)[..., None]
    else:
        cap_arr = arr
    base = pull_push_fill(cap_arr, valid)
    result: dict[str, Any] = {"pull_push": base.copy(), "method": method}
    if method != "structure" or not np.any(holes):
        result.update({"filled": base, "alpha_hole": holes.astype(np.float64)})
        if one_channel:
            result["filled"] = result["filled"][..., 0]
            result["pull_push"] = result["pull_push"][..., 0]
        return result
    if method not in ("structure", "isotropic"):
        raise ValueError(f"unknown inpainting method: {method}")

    # --- Structure tensor on the pull-pushed luminance ------------------------
    # Pull-push bridges the hole smoothly, so there is no artificial step at the
    # hole boundary; straight background lines keep their gradient orientation.
    luma = np.maximum(base_full, 0.0) @ LUMA_REC709
    luma_n = (luma - luma.min()) / max(float(luma.max() - luma.min()), 1e-6)
    jxx, jxy, jyy = structure_tensor(
        luma_n, sigma=tensor_sigma, integration_sigma=tensor_integration_sigma
    )
    jxx, jxy, jyy = _fill_tensor_into_holes(jxx, jxy, jyy, ~holes)
    tx, ty, nx, ny, coherence = tensor_orientation(jxx, jxy, jyy)
    # Normalize the tangent field to unit length.
    tnorm = np.hypot(tx, ty)
    tx = np.where(tnorm > 1e-9, tx / np.maximum(tnorm, 1e-9), 1.0)
    ty = np.where(tnorm > 1e-9, ty / np.maximum(tnorm, 1e-9), 0.0)

    # --- Line-tracing fill along structure-tensor tangents -------------------
    # Every hole pixel launches two walkers (+t and -t), re-reading the tangent
    # field at each step, until they exit the hole. Both boundary hits are
    # blended by inverse distance (exact linear interpolation across the hole).
    h, w = holes.shape
    known_mask = (~holes).astype(np.float64)
    src_img = np.where(holes[..., None], base, arr)
    hole_ys, hole_xs = np.nonzero(holes)
    n_hole = hole_ys.size
    step = 0.8
    max_steps = int(max(iterations * 2, 24))
    coh_h = np.clip(coherence[hole_ys, hole_xs], 0.0, 1.0)

    def _walk(sign: float) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
        """Walk along +t (sign=+1) or -t (sign=-1); return hit color, dist, hit flag."""
        ys = hole_ys.astype(np.float64).copy()
        xs = hole_xs.astype(np.float64).copy()
        dy_dir = sign * ty[hole_ys, hole_xs].copy()
        dx_dir = sign * tx[hole_ys, hole_xs].copy()
        # First step goes immediately in the chosen tangent direction.
        ys = ys + step * dy_dir
        xs = xs + step * dx_dir
        alive = np.ones(n_hole, dtype=bool)
        hit = np.zeros(n_hole, dtype=bool)
        hit_dist = np.full(n_hole, float(max_steps * step + 1.0), dtype=np.float64)
        hit_color = base[hole_ys, hole_xs].copy()
        for step_i in range(max_steps):
            if not np.any(alive):
                break
            idx = np.nonzero(alive)[0]
            py = ys[idx]
            px = xs[idx]
            inb = (py >= 0.0) & (py <= h - 1.0) & (px >= 0.0) & (px <= w - 1.0)
            if not np.all(inb):
                out_idx = idx[~inb]
                alive[out_idx] = False
                idx = idx[inb]
                py = py[inb]
                px = px[inb]
                if idx.size == 0:
                    continue
            # Read tangent at walker position and keep sign aligned with motion.
            txs = map_coordinates(tx, [py, px], order=1, mode="nearest")
            tys = map_coordinates(ty, [py, px], order=1, mode="nearest")
            ddx = dx_dir[idx]
            ddy = dy_dir[idx]
            flip = (txs * ddx + tys * ddy) < 0.0
            txs = np.where(flip, -txs, txs)
            tys = np.where(flip, -tys, tys)
            nrm = np.hypot(txs, tys)
            ok = nrm > 1e-6
            txs = np.where(ok, txs / np.maximum(nrm, 1e-6), ddx)
            tys = np.where(ok, tys / np.maximum(nrm, 1e-6), ddy)
            dx_dir[idx] = txs
            dy_dir[idx] = tys
            # Known-region test at the walker's current position
            kvals = map_coordinates(known_mask, [py, px], order=1, mode="nearest")
            now_hit = kvals > 0.5
            if np.any(now_hit):
                hidx = idx[now_hit]
                # Step 1 px past the hole boundary before reading colour so the
                # bilinear sample is pure known-pixel data (no hole-side mixing).
                hy = np.clip(py[now_hit] + 1.0 * tys[now_hit], 0.0, h - 1.0)
                hx = np.clip(px[now_hit] + 1.0 * txs[now_hit], 0.0, w - 1.0)
                for c in range(src_img.shape[2]):
                    hit_color[hidx, c] = map_coordinates(
                        src_img[..., c], [hy, hx], order=1, mode="nearest"
                    )
                hit_dist[hidx] = (step_i + 1) * step
                hit[hidx] = True
                alive[hidx] = False
            # Advance the remaining walkers
            still = ~now_hit
            if np.any(still):
                sidx = idx[still]
                ys[sidx] = py[still] + step * tys[still]
                xs[sidx] = px[still] + step * txs[still]
        return hit_color, hit_dist, hit

    fwd_col, fwd_dist, fwd_hit = _walk(+1.0)
    bwd_col, bwd_dist, bwd_hit = _walk(-1.0)
    traced = base[hole_ys, hole_xs].copy()
    both = fwd_hit & bwd_hit
    if np.any(both):
        wf = bwd_dist[both] / (fwd_dist[both] + bwd_dist[both])
        traced[both] = fwd_col[both] * wf[:, None] + bwd_col[both] * (1.0 - wf)[:, None]
    only_f = fwd_hit & ~bwd_hit
    only_b = bwd_hit & ~fwd_hit
    traced[only_f] = fwd_col[only_f]
    traced[only_b] = bwd_col[only_b]
    any_hit = fwd_hit | bwd_hit
    # Confidence: coherent edges trace along the line, flat areas use Pull-Push.
    w_trace = np.clip(coh_h * 1.6 + 0.10, 0.0, 1.0)
    # Both-side hits must agree in color (a real straight line continues across
    # the hole); large arbitrary holes with mismatched boundary colors fall back
    # to the clean Pull-Push fill instead of producing streaks.
    agree = np.zeros(n_hole, dtype=np.float64)
    both_den = np.linalg.norm(fwd_col, axis=1) + np.linalg.norm(bwd_col, axis=1) + 0.05
    both_rel = np.linalg.norm(fwd_col - bwd_col, axis=1) / both_den
    agree[both] = np.exp(-((both_rel[both] / 0.30) ** 2))
    agree[only_f | only_b] = 0.35
    w_trace = np.where(any_hit, w_trace * agree, 0.0)
    base_h = base[hole_ys, hole_xs]
    filled = arr.copy()
    trace_blend = base_h * (1.0 - w_trace[:, None]) + traced * w_trace[:, None]
    filled[hole_ys, hole_xs] = trace_blend
    result.update(
        {
            "filled": filled[..., 0] if one_channel else filled,
            "orientation_tangent": (tx, ty),
            "orientation_normal": (nx, ny),
            "coherence": coherence,
            "structure_tensor": (jxx, jxy, jyy),
            "alpha_hole": holes.astype(np.float64),
            "trace_hit_fraction": float(any_hit.mean()) if n_hole else 0.0,
        }
    )
    if one_channel:
        result["pull_push"] = result["pull_push"][..., 0]
    return result


# ---------------------------------------------------------------------------
# Stage 12 & 18: linear-space specular extraction
# ---------------------------------------------------------------------------


@dataclass
class SpecularPoints:
    xs: np.ndarray
    ys: np.ndarray
    rgb: np.ndarray          # (N, 3) peak linear radiance color
    energy_rgb: np.ndarray   # (N, 3) integrated excess flux (radiance * px^2)
    coc_px: np.ndarray       # (N,) signed CoC at the point
    luma: np.ndarray         # (N,)
    sign: str = "background"

    def __len__(self) -> int:
        return int(self.xs.size)

    def subset(self, idx: np.ndarray) -> "SpecularPoints":
        return SpecularPoints(
            xs=self.xs[idx], ys=self.ys[idx], rgb=self.rgb[idx],
            energy_rgb=self.energy_rgb[idx], coc_px=self.coc_px[idx],
            luma=self.luma[idx], sign=self.sign,
        )


def empty_specular_points(sign: str = "background") -> SpecularPoints:
    z = np.zeros((0,), dtype=np.float64)
    z3 = np.zeros((0, 3), dtype=np.float64)
    return SpecularPoints(xs=z, ys=z, rgb=z3, energy_rgb=z3, coc_px=z, luma=z, sign=sign)


def extract_specular_points(
    rgb: np.ndarray,
    coc_px: np.ndarray,
    sign: str = "background",
    abs_threshold: float = 2.2,
    relative_threshold: float = 3.0,
    nms_radius: int = 2,
    local_sigma_px: float = 4.0,
    core_radius: int = 2,
    max_points: int = 65536,
    coc_gate: float = 1.5,
) -> SpecularPoints:
    """Extract bright linear-space point highlights into a sparse list.

    Background: ``coc_px > coc_gate``; foreground: ``coc_px < -coc_gate``.
    A pixel is a specular peak when its luma exceeds ``abs_threshold`` AND
    ``relative_threshold * G_local(luma)`` (suppressing diffuse bright lines),
    is a local maximum, and survives greedy non-maximum suppression by luma.
    ``energy_rgb`` is the background-subtracted excess integrated over a
    ``(2 core_radius + 1)^2`` window around the peak.
    """
    img = np.maximum(np.asarray(rgb, dtype=np.float64), 0.0)
    if img.ndim == 2:
        img = np.repeat(img[..., None], 3, axis=-1)
    coc = np.asarray(coc_px, dtype=np.float64)
    h, w = coc.shape
    luma = img @ LUMA_REC709
    if sign == "background":
        eligible = coc > coc_gate
    elif sign == "foreground":
        eligible = coc < -coc_gate
    else:
        raise ValueError("sign must be 'background' or 'foreground'")
    local_mean = gaussian_filter(luma, sigma=float(max(local_sigma_px, 0.5)), mode="nearest")
    # LoG blob response rejects straight ridges (neon lines) while keeping dots.
    blob = -gaussian_laplace(luma, sigma=1.1) * (1.1**2)
    cand = (
        eligible
        & (luma > abs_threshold)
        & (luma > relative_threshold * local_mean)
        & (blob > 0.04 * np.maximum(luma, 1e-6))
    )
    if not np.any(cand):
        return empty_specular_points(sign)
    size = 2 * int(nms_radius) + 1
    lmax = maximum_filter(luma, size=size, mode="nearest")
    peaks = cand & (luma >= lmax - 1e-9)
    ys, xs = np.nonzero(peaks)
    if ys.size == 0:
        return empty_specular_points(sign)
    vals = luma[ys, xs]
    order = np.argsort(-vals, kind="stable")
    ys, xs, vals = ys[order], xs[order], vals[order]
    selected: list[tuple[int, int]] = []
    r_nms2 = float(nms_radius * nms_radius)
    # spatial hash grid for fast NMS
    grid: dict[tuple[int, int], list[int]] = {}
    cell = max(int(nms_radius) + 1, 1)
    for y, x, v in zip(ys, xs, vals):
        gy, gx = int(y) // cell, int(x) // cell
        ok = True
        for ny_ in range(gy - 1, gy + 2):
            for nx_ in range(gx - 1, gx + 2):
                for idx in grid.get((ny_, nx_), ()):
                    py, px = selected[idx]
                    if (py - int(y)) ** 2 + (px - int(x)) ** 2 <= r_nms2:
                        ok = False
                        break
                if not ok:
                    break
            if not ok:
                break
        if ok:
            grid.setdefault((gy, gx), []).append(len(selected))
            selected.append((int(y), int(x)))
            if len(selected) >= max_points:
                break
    n = len(selected)
    sy = np.array([p[0] for p in selected], dtype=np.int64)
    sx = np.array([p[1] for p in selected], dtype=np.int64)
    cr = int(max(core_radius, 1))
    rgb_out = np.zeros((n, 3), dtype=np.float64)
    energy = np.zeros((n, 3), dtype=np.float64)
    r2 = np.zeros(n, dtype=np.float64)
    for i, (py, px) in enumerate(selected):
        y0, y1 = max(py - cr, 0), min(py + cr + 1, h)
        x0, x1 = max(px - cr, 0), min(px + cr + 1, w)
        patch = img[y0:y1, x0:x1]
        # Border ring median as local background estimate
        ring = np.concatenate([patch[0], patch[-1], patch[:, 0], patch[:, -1]], axis=0)
        bg = np.median(ring, axis=0)
        excess = np.maximum(patch - bg[None, None, :], 0.0)
        energy[i] = excess.sum(axis=(0, 1))
        rgb_out[i] = img[py, px]
        r2[i] = float(coc[py, px])
    return SpecularPoints(xs=sx, ys=sy, rgb=rgb_out, energy_rgb=energy, coc_px=r2, luma=luma[sy, sx], sign=sign)


def remove_speculars(
    rgb: np.ndarray,
    points: SpecularPoints,
    radius: int = 3,
    threshold_ratio: float = 0.35,
    fill_sigma: float | None = None,
) -> np.ndarray:
    """Remove extracted specular cores from a diffuse image (normalized fill)."""
    arr = np.asarray(rgb, dtype=np.float64).copy()
    if len(points) == 0:
        return arr
    h, w = arr.shape[:2]
    luma = arr @ LUMA_REC709
    pts_luma = np.zeros((h, w), dtype=np.float64)
    mask = np.zeros((h, w), dtype=bool)
    r = int(max(radius, 1))
    yy, xx = np.mgrid[-r : r + 1, -r : r + 1]
    disc = (xx * xx + yy * yy) <= (r + 0.25) ** 2
    for px, py, pk in zip(points.xs, points.ys, points.luma):
        y0, y1 = max(int(py) - r, 0), min(int(py) + r + 1, h)
        x0, x1 = max(int(px) - r, 0), min(int(px) + r + 1, w)
        sub_y = yy[y0 - (int(py) - r) : y1 - (int(py) - r), :]
        sub_x = xx[:, x0 - (int(px) - r) : x1 - (int(px) - r)]
        d_sub = disc[y0 - (int(py) - r) : y1 - (int(py) - r), x0 - (int(px) - r) : x1 - (int(px) - r)]
        local_l = luma[y0:y1, x0:x1]
        mask[y0:y1, x0:x1] |= d_sub & (local_l > threshold_ratio * float(pk) * 0.25)
    if not np.any(mask):
        return arr
    valid = (~mask).astype(np.float64)
    sigma = float(fill_sigma) if fill_sigma is not None else float(radius + 2.0)
    w_blur = gaussian_filter(valid, sigma=sigma, mode="nearest")
    filled = np.empty_like(arr)
    for c in range(3):
        num = gaussian_filter(arr[..., c] * valid, sigma=sigma, mode="nearest")
        filled[..., c] = num / np.maximum(w_blur, 1e-6)
    arr[mask] = filled[mask]
    return arr


# ---------------------------------------------------------------------------
# Stage 13: mip pyramid
# ---------------------------------------------------------------------------


def build_mip_pyramid(image: np.ndarray, levels: int = 6) -> list[np.ndarray]:
    """Build ``levels`` mip levels by successive 2x2 box reduction."""
    arr = np.asarray(image, dtype=np.float64)
    pyramid = [arr]
    for _ in range(1, int(max(levels, 1))):
        prev = pyramid[-1]
        if min(prev.shape[0], prev.shape[1]) < 4:
            break
        pyramid.append(_downsample_2x2(prev))
    return pyramid


def select_mip_level(radius_px: np.ndarray | float, max_level: int, divisor: float = 1.5) -> np.ndarray:
    """Discrete mip level for a CoC radius in pixels."""
    r = np.asarray(radius_px, dtype=np.float64)
    lvl = np.floor(np.log2(np.maximum(r, 1e-3) / float(divisor)))
    return np.clip(lvl, 0, max_level).astype(np.int64)


# ---------------------------------------------------------------------------
# Stage 14: discontinuity-only 4-layer occlusion split
# ---------------------------------------------------------------------------


def partition_foreground_layers(
    coc_px: np.ndarray,
    bg_threshold: float = 0.5,
    jump_threshold: float = 1.5,
    max_layers: int = 4,
    min_layer_fraction: float = 0.004,
    n_bins: int = 48,
) -> dict[str, Any]:
    """Partition foreground (CoC < -0.5 px) into at most 4 layers.

    CoC depth jumps (|grad CoC| > jump_threshold) weight a 1D histogram of
    foreground CoC magnitudes; its dominant peaks become layer centers (merged
    when closer than 25% in log-blur space, capped at ``max_layers``). Every
    foreground pixel is assigned to the nearest center, cleaned with a 3x3
    median filter. Layers are returned far-to-near: ``L0`` (farthest) has the
    smallest |CoC|, ``L3`` (nearest) the largest.
    """
    coc = np.asarray(coc_px, dtype=np.float64)
    fg = coc < -float(bg_threshold)
    h, w = coc.shape
    if not np.any(fg):
        return {"layers": [], "layer_index": np.full((h, w), -1, dtype=np.int64), "centers_coc": np.zeros(0)}
    s = np.where(fg, -coc, 0.0)
    gy, gx = np.gradient(coc)
    grad_mag = np.hypot(gx, gy)
    jump = fg & (grad_mag > float(jump_threshold))
    weights = np.where(fg, 1.0, 0.0) * (1.0 + 4.0 * jump)
    s_vals = s[fg]
    w_vals = weights[fg]
    s_min = max(float(np.percentile(s_vals, 0.5)), float(bg_threshold))
    s_max = float(np.percentile(s_vals, 99.5))
    if s_max <= s_min * 1.02:
        centers = [float(np.median(s_vals))]
    else:
        # Log-spaced bins so layers across huge DoF scale evenly.
        edges = np.geomspace(s_min, s_max * 1.001, int(n_bins) + 1)
        hist, _ = np.histogram(s_vals, bins=edges, weights=w_vals)
        centers_bin = np.sqrt(edges[:-1] * edges[1:])
        smooth = gaussian_filter(hist.astype(np.float64), sigma=1.15, mode="nearest")
        peaks: list[tuple[float, float]] = []
        for i in range(len(smooth)):
            left = smooth[i - 1] if i > 0 else -1.0
            right = smooth[i + 1] if i < len(smooth) - 1 else -1.0
            if smooth[i] > 0.0 and smooth[i] >= left and smooth[i] >= right:
                peaks.append((float(smooth[i]), float(centers_bin[i])))
        if not peaks:
            peaks = [(1.0, float(np.median(s_vals)))]
        # Merge peaks closer than 25% in log-space (keep the taller peak).
        peaks.sort(reverse=True)
        merged: list[tuple[float, float]] = []
        for height, center in peaks:
            if all(abs(math.log(center / c0)) > 0.25 for _, c0 in merged):
                merged.append((height, center))
        max_peaks = max(float(x[0]) for x in merged)
        merged = [p for p in merged if p[0] >= 0.045 * max_peaks]
        merged.sort(key=lambda p: p[0], reverse=True)
        merged = merged[: int(max_layers)]
        centers = sorted(c for _, c in merged)
        # Drop tiny layers: require >= min_layer_fraction of foreground pixels.
        keep: list[float] = []
        for c in centers:
            nearest = np.argmin(np.abs(np.log(np.maximum(s_vals, 1e-6) / c)))
            del nearest
        # Re-assign and drop components smaller than threshold via pixel counts.
    centers_arr = np.asarray(sorted(centers), dtype=np.float64)
    # Assign foreground pixels to nearest center in log space (edge-aware).
    log_s = np.log(np.maximum(s, s_min * 0.5))
    log_c = np.log(np.maximum(centers_arr, 1e-6))
    dist = np.abs(log_s[..., None] - log_c[None, None, :])
    assign = np.argmin(dist, axis=-1).astype(np.int64)
    assign = np.where(fg, assign, -1)
    # Clean speckle with 3x3 median filter (foreground only).
    if np.any(fg) and centers_arr.size > 1:
        med = median_filter(np.where(fg, assign, 0), size=3, mode="nearest")
        assign = np.where(fg, med, -1)
    # Drop layers with negligible area, re-indexing contiguous far->near.
    fg_count = int(fg.sum())
    kept_layers: list[dict[str, Any]] = []
    kept_centers: list[float] = []
    new_idx = 0
    remap = np.full(centers_arr.size, -1, dtype=np.int64)
    for k in range(centers_arr.size):
        mask_k = fg & (assign == k)
        if int(mask_k.sum()) < max(int(min_layer_fraction * fg_count), 1):
            continue
        # Ensure ordering far -> near (ascending |CoC|)
        remap[k] = new_idx
        kept_centers.append(float(centers_arr[k]))
        kept_layers.append(
            {
                "index": new_idx,
                "name": f"L{new_idx}",
                "coc_center": -float(centers_arr[k]),
                "coverage": float(mask_k.sum()) / float(max(fg_count, 1)),
                "mask": mask_k,
            }
        )
        new_idx += 1
    layer_index = np.full((h, w), -1, dtype=np.int64)
    for k in range(centers_arr.size):
        if remap[k] >= 0:
            layer_index[fg & (assign == k)] = remap[k]
    # Any leftover foreground pixels (from dropped layers) go to nearest kept layer.
    leftover = fg & (layer_index < 0)
    if np.any(leftover) and kept_centers:
        kc = np.log(np.asarray(kept_centers, dtype=np.float64))
        d2 = np.abs(log_s[..., None] - kc[None, None, :])
        nearest = np.argmin(d2, axis=-1).astype(np.int64)
        layer_index[leftover] = nearest[leftover]
        for layer in kept_layers:
            layer["mask"] = layer_index == layer["index"]
            layer["coverage"] = float(layer["mask"].sum()) / float(max(fg_count, 1))
    kept_centers_arr = np.asarray(kept_centers, dtype=np.float64)
    return {
        "layers": kept_layers,
        "layer_index": layer_index,
        "centers_coc": -kept_centers_arr if kept_centers_arr.size else kept_centers_arr,
        "jump_fraction": float(jump.sum()) / float(max(fg_count, 1)),
    }


# ---------------------------------------------------------------------------
# Stage 15 & 19: radial-rotated PSF gather
# ---------------------------------------------------------------------------

_VOGEL_GOLDEN_ANGLE = math.pi * (3.0 - math.sqrt(5.0))


def _vogel_disk_samples(n_samples: int) -> tuple[np.ndarray, np.ndarray]:
    """Stratified equal-area disk samples ``(v, u)`` in unit-ball coordinates."""
    n = int(max(n_samples, 1))
    k = np.arange(n, dtype=np.float64) + 0.5
    r = np.sqrt(k / n)
    th = k * _VOGEL_GOLDEN_ANGLE
    return r * np.sin(th), r * np.cos(th)


def _atlas_pixel_lookup(kernel: np.ndarray, v: np.ndarray, u: np.ndarray) -> np.ndarray:
    """Bilinear lookup inside one ``cell x cell x 3`` kernel at unit-ball coords."""
    cell = kernel.shape[0]
    center = 0.5 * (cell - 1)
    radius_px = 0.5 * cell - 1.0
    col = np.clip(center + v * radius_px, 0.0, cell - 1.0001)
    row = np.clip(center - u * radius_px, 0.0, cell - 1.0001)
    c0 = np.floor(col).astype(np.int64)
    r0 = np.floor(row).astype(np.int64)
    c1 = np.minimum(c0 + 1, cell - 1)
    r1 = np.minimum(r0 + 1, cell - 1)
    fc = (col - c0)[:, None]
    fr = (row - r0)[:, None]
    k00 = kernel[r0, c0]
    k01 = kernel[r0, c1]
    k10 = kernel[r1, c0]
    k11 = kernel[r1, c1]
    out = (k00 * (1 - fc) + k01 * fc) * (1 - fr) + (k10 * (1 - fc) + k11 * fc) * fr
    inside = (v * v + u * u) <= 1.0
    out[~inside] = 0.0
    return out


@dataclass
class _GatherTable:
    v: np.ndarray                 # (K,)
    u: np.ndarray                 # (K,)
    row: int
    cols: int
    wnorm: np.ndarray             # (cols, K, 3) normalized PSF weights per column cell


_GATHER_TABLE_CACHE: dict[tuple[str, int], _GatherTable] = {}


def _atlas_content_digest(atlas: np.ndarray) -> str:
    """Content hash for the gather-table cache (safe against id reuse/mutation)."""
    import hashlib

    arr = np.ascontiguousarray(atlas)
    h = hashlib.blake2b(digest_size=12)
    h.update(str(arr.shape).encode("ascii"))
    h.update(arr.view(np.uint8).reshape(-1))
    return h.hexdigest()


def _get_gather_table(atlas: np.ndarray, samples: int) -> _GatherTable:
    rows, cols, cell, _, channels = atlas.shape
    key = (_atlas_content_digest(atlas), int(samples))
    cached = _GATHER_TABLE_CACHE.get(key)
    if cached is not None:
        return cached
    v, u = _vogel_disk_samples(samples)
    row = int(round(rows / 2.0 - 0.5))
    wnorm = np.zeros((cols, samples, 3), dtype=np.float32)
    for c in range(cols):
        kernel = np.asarray(atlas[row, c, ..., :3], dtype=np.float64)
        w = _atlas_pixel_lookup(kernel, v, u)  # (K, 3)
        # Normalize so a constant source image gathers to itself (energy = 1).
        sums = w.sum(axis=0)
        for ch in range(3):
            if sums[ch] > 1e-12:
                wnorm[c, :, ch] = (w[:, ch] / sums[ch]).astype(np.float32)
            else:
                wnorm[c, :, ch] = np.float32(1.0 / samples)
    table = _GatherTable(v=v, u=u, row=row, cols=cols, wnorm=wnorm)
    _GATHER_TABLE_CACHE[key] = table
    if len(_GATHER_TABLE_CACHE) > 8:
        # Drop oldest entries (id-based cache; atlas mutation is not expected).
        for old_key in list(_GATHER_TABLE_CACHE.keys())[:-8]:
            _GATHER_TABLE_CACHE.pop(old_key, None)
    return table


def _field_height_map(h: int, w: int) -> np.ndarray:
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    dx = (xx - 0.5 * (w - 1)) / max(w / 2.0, 1.0)
    dy = (yy - 0.5 * (h - 1)) / max(h / 2.0, 1.0)
    field = np.hypot(dx, dy) / math.sqrt(2.0)
    return np.clip(field, 0.0, 1.0)


def psf_gather(
    source_image: np.ndarray,
    coc_map: np.ndarray,
    atlas: np.ndarray,
    samples: int = 448,
    mip_pyramid: Sequence[np.ndarray] | None = None,
    support: np.ndarray | None = None,
    outside_value: float = 0.0,
    max_coc_px: float | None = None,
    min_coc_px: float = 0.5,
    chunk_samples: int = 24,
) -> np.ndarray:
    """Radial-rotated, mip-selected stratified PSF gather (Stages 15 & 19).

    For each pixel with signed CoC diameter ``coc_map`` the kernel's ``+u``
    (top) axis rotates onto the radial frame vector pointing away from the
    frame center; ``(v, u)`` samples of the PSF atlas cell at the pixel's field
    height are mapped to image offsets ``(u*e_r + v*e_t) * radius`` where
    ``radius = |CoC|/2``. Mip level follows ``floor(log2(radius / 1.5))``.
    Supports RGB images (3 channels) or single-channel maps (alpha). Pixels
    outside ``support`` receive ``outside_value``; pixels with diameter below
    ``min_coc_px`` copy the source image.
    """
    src = np.asarray(source_image, dtype=np.float64)
    one_channel = src.ndim == 2
    if one_channel:
        src_c = src[..., None]
    else:
        src_c = src
    h, w, c_count = src_c.shape
    coc = np.abs(np.nan_to_num(np.asarray(coc_map, dtype=np.float64), nan=0.0, posinf=0.0, neginf=0.0))
    if coc.shape != (h, w):
        raise ValueError("coc_map must match source spatial shape")
    if support is None:
        support = np.ones((h, w), dtype=bool)
    else:
        support = np.asarray(support, dtype=bool)
    if max_coc_px is None:
        max_coc_px = 0.14 * float(max(w, h))
    radius = np.minimum(0.5 * coc, 0.5 * float(max_coc_px))
    out = np.full((h, w, c_count), float(outside_value), dtype=np.float64)

    # Pixels that are sharp enough (or single-pixel) copy the source directly.
    flat_mask = support & (coc < float(min_coc_px))
    out[flat_mask] = src_c[flat_mask]

    gather_mask = support & (~flat_mask)
    if not np.any(gather_mask):
        return out[..., 0] if one_channel else out

    # --- Mip pyramid of the source (built if not supplied) --------------------
    if mip_pyramid is None:
        pyramid = build_mip_pyramid(src_c, levels=6)
    else:
        pyramid = list(mip_pyramid)
        if pyramid[0].ndim == 2:
            pyramid = [p[..., None] for p in pyramid]
    max_level = len(pyramid) - 1

    # --- Atlas weights (per column cell at the middle row) -------------------
    table = _get_gather_table(atlas, int(samples))
    cols = table.cols
    rows_n = int(atlas.shape[0])

    ys_g, xs_g = np.nonzero(gather_mask)
    field_vals = _field_height_map(h, w)[ys_g, xs_g]
    # Atlas column interpolation (nearest cell along the field axis, matching
    # atlas_cell_for_field) expressed directly in field space.
    dx_c = (cols - 0.5 - cols / 2.0) / (cols / 2.0)
    dy_c = (rows_n - 0.5 - rows_n / 2.0) / (rows_n / 2.0)
    corner_norm = math.hypot(dx_c, dy_c) / math.sqrt(2.0)
    col_f = (field_vals * corner_norm * math.sqrt(2.0)) * (cols / 2.0) + cols / 2.0 - 0.5
    col_idx = np.clip(np.rint(col_f).astype(np.int64), 0, cols - 1)
    radius_g = radius[ys_g, xs_g]
    levels_g = select_mip_level(radius_g, max_level)

    # Radial / tangential basis at each gathered pixel.
    cx, cy = 0.5 * (w - 1), 0.5 * (h - 1)
    rx = xs_g - cx
    ry = ys_g - cy
    rho = np.hypot(rx, ry)
    ex = np.where(rho > 1e-6, rx / np.maximum(rho, 1e-6), 1.0)
    ey = np.where(rho > 1e-6, ry / np.maximum(rho, 1e-6), 0.0)
    tx = -ey
    ty = ex

    v_all, u_all = table.v, table.u
    wnorm_cells = table.wnorm  # (cols, K, 3)

    for level in np.unique(levels_g):
        sel = levels_g == level
        ys_l = ys_g[sel]
        xs_l = xs_g[sel]
        rad_l = radius_g[sel]
        cells_l = col_idx[sel]
        n_pix = ys_l.size
        ex_l, ey_l, tx_l, ty_l = ex[sel], ey[sel], tx[sel], ty[sel]
        scale = float(2**int(level))
        mip = pyramid[int(level)]
        # Normalized PSF weights for this pixel set: (K, n_pix) per channel
        w_l = wnorm_cells[cells_l]  # (n_pix, K, 3)
        acc = np.zeros((n_pix, c_count), dtype=np.float64)
        for s0 in range(0, int(samples), int(chunk_samples)):
            s1 = min(s0 + int(chunk_samples), int(samples))
            vk = v_all[s0:s1][:, None]
            uk = u_all[s0:s1][:, None]
            ox = (vk * tx_l[None, :] + uk * ex_l[None, :]) * rad_l[None, :]
            oy = (vk * ty_l[None, :] + uk * ey_l[None, :]) * rad_l[None, :]
            cxs = (xs_l[None, :] + ox + 0.5) / scale - 0.5
            cys = (ys_l[None, :] + oy + 0.5) / scale - 0.5
            for ch in range(c_count):
                vals = map_coordinates(
                    mip[..., ch], [cys, cxs], order=1, mode="nearest", prefilter=False
                )
                w_ch = w_l[:, s0:s1, min(ch, 2)].T  # (Ns, n_pix)
                acc[:, ch] += np.einsum("sn,sn->n", vals, w_ch)
        out[ys_l, xs_l] = acc
    return out[..., 0] if one_channel else out


# ---------------------------------------------------------------------------
# Stages 16 & 20: Richardson-Lucy deconvolution + RGB bokeh ball splatting
# ---------------------------------------------------------------------------


def _fft_convolve_same(image: np.ndarray, kernel: np.ndarray) -> np.ndarray:
    from scipy.signal import fftconvolve

    # Pad image so 'same' correlation/convolution doesn't wrap edges badly
    return fftconvolve(image, kernel, mode="same")


def richardson_lucy(
    image: np.ndarray,
    psf: np.ndarray,
    iterations: int = 4,
    eps: float = 1e-8,
) -> np.ndarray:
    """Richardson-Lucy deconvolution (3-5 iterations typical).

    ``image`` may be 2D or (H, W, C); ``psf`` is a 2D kernel normalized to sum
    to 1. Uses reflected PSF correlation via FFT convolution (``psf`` flipped).
    """
    img = np.asarray(image, dtype=np.float64)
    k = np.asarray(psf, dtype=np.float64)
    k = np.maximum(k, 0.0)
    k = k / max(float(k.sum()), 1e-12)
    k_flip = k[::-1, ::-1]

    def _deconv(obs: np.ndarray) -> np.ndarray:
        obs = np.maximum(obs, 0.0)
        est = np.maximum(obs.copy(), eps)
        for _ in range(int(iterations)):
            blurred = np.maximum(_fft_convolve_same(est, k), eps)
            ratio = obs / blurred
            correction = _fft_convolve_same(ratio, k_flip)
            est = np.maximum(est * correction, eps)
        return est

    if img.ndim == 2:
        return _deconv(img)
    out = np.empty_like(img)
    for c in range(img.shape[2]):
        out[..., c] = _deconv(img[..., c])
    return out


def gaussian_psf_kernel(size: int, sigma: float) -> np.ndarray:
    """Small normalized 2D Gaussian PSF kernel (odd size)."""
    size = int(max(size, 3))
    if size % 2 == 0:
        size += 1
    ax = np.arange(size, dtype=np.float64) - 0.5 * (size - 1)
    yy, xx = np.meshgrid(ax, ax, indexing="ij")
    k = np.exp(-(xx * xx + yy * yy) / (2.0 * max(sigma, 1e-3) ** 2))
    return k / k.sum()


def refine_specular_points(
    rgb: np.ndarray,
    points: SpecularPoints,
    iterations: int = 4,
    native_sigma_px: float = 0.9,
    patch_radius: int = 5,
) -> SpecularPoints:
    """Strip native iPhone lens blur from specular patches with RL iterations.

    Each point patch (``2*patch_radius+1`` square) is deconvolved with a small
    Gaussian native PSF; the sharpened peak chromaticity replaces ``rgb`` while
    the integrated excess flux ``energy_rgb`` is conserved.
    """
    if len(points) == 0:
        return points
    img = np.maximum(np.asarray(rgb, dtype=np.float64), 0.0)
    if img.ndim == 2:
        img = np.repeat(img[..., None], 3, axis=-1)
    h, w = img.shape[:2]
    r = int(max(patch_radius, 1))
    size = 2 * r + 1
    kernel = gaussian_psf_kernel(size, native_sigma_px)
    new_rgb = points.rgb.copy()
    for i, (px, py) in enumerate(zip(points.xs, points.ys)):
        px, py = int(px), int(py)
        y0, y1 = py - r, py + r + 1
        x0, x1 = px - r, px + r + 1
        cy0, cy1 = max(y0, 0), min(y1, h)
        cx0, cx1 = max(x0, 0), min(x1, w)
        patch = np.zeros((size, size, 3), dtype=np.float64)
        patch[cy0 - y0 : cy1 - y0, cx0 - x0 : cx1 - x0] = img[cy0:cy1, cx0:cx1]
        # Remove small pedestal to avoid deconvolving background structure
        pedestal = np.median(patch.reshape(-1, 3), axis=0)
        excess = np.maximum(patch - pedestal[None, None, :], 0.0)
        sharp = richardson_lucy(excess, kernel, iterations=iterations)
        sharp_luma = sharp @ LUMA_REC709
        peak_idx = np.unravel_index(int(np.argmax(sharp_luma)), sharp_luma.shape)
        peak_rgb = np.maximum(sharp[peak_idx], 0.0)
        peak_l = float(peak_rgb @ LUMA_REC709)
        flux_l = float(points.energy_rgb[i] @ LUMA_REC709)
        if peak_l > 1e-9 and flux_l > 0.0:
            # Keep flux conserved, use sharpened peak chromaticity.
            new_rgb[i] = peak_rgb / peak_l * max(float(points.luma[i]), flux_l)
    return SpecularPoints(
        xs=points.xs, ys=points.ys, rgb=new_rgb, energy_rgb=points.energy_rgb.copy(),
        coc_px=points.coc_px.copy(), luma=points.luma.copy(), sign=points.sign,
    )


def splat_bokeh_balls(
    canvas: np.ndarray,
    points: SpecularPoints,
    atlas: np.ndarray,
    sign: int | str = "rear",
    frame_wh: tuple[int, int] | None = None,
    max_radius_px: float | None = None,
    energy_scale: float = 1.0,
) -> np.ndarray:
    """Additively splat full-resolution RGB PSF bokeh balls for specular points.

    Each point's integrated energy ``energy_rgb`` is distributed over its CoC
    disk with the radial-rotated atlas PSF at the point's field height; the
    weights are renormalized over the rendered grid so energy is conserved.
    """
    out = np.asarray(canvas, dtype=np.float64).copy()
    if len(points) == 0:
        return out
    h, w = out.shape[:2]
    if frame_wh is None:
        frame_wh = (w, h)
    fw, fh = frame_wh
    cx, cy = 0.5 * (w - 1), 0.5 * (h - 1)
    if max_radius_px is None:
        max_radius_px = 0.18 * float(max(w, h))
    key = "front" if (isinstance(sign, str) and sign == "front") or (not isinstance(sign, str) and sign < 0) else "rear"
    del key  # sign only selects which pre-baked atlas was supplied
    for i in range(len(points)):
        x0 = float(points.xs[i])
        y0 = float(points.ys[i])
        energy = np.maximum(points.energy_rgb[i], 0.0) * float(energy_scale)
        if float(energy.sum()) <= 0.0:
            continue
        rad = min(abs(float(points.coc_px[i])) * 0.5, float(max_radius_px))
        field = min(1.0, math.hypot((x0 - 0.5 * (fw - 1)) / max(fw / 2.0, 1.0), (y0 - 0.5 * (fh - 1)) / max(fh / 2.0, 1.0)) / math.sqrt(2.0))
        if rad < 1.2:
            # Essentially in focus: bilinear delta splat
            ix, iy = int(round(x0)), int(round(y0))
            if 0 <= ix < w and 0 <= iy < h:
                out[iy, ix] += energy
            continue
        half = int(math.ceil(rad * 1.05)) + 1
        ya, yb = max(int(math.floor(y0)) - half, 0), min(int(math.ceil(y0)) + half + 1, h)
        xa, xb = max(int(math.floor(x0)) - half, 0), min(int(math.ceil(x0)) + half + 1, w)
        if ya >= yb or xa >= xb:
            continue
        yy, xx = np.mgrid[ya:yb, xa:xb].astype(np.float64)
        dx = xx - x0
        dy = yy - y0
        # Rotate global offsets into kernel (v tangential, u outward) coords.
        rx = x0 - 0.5 * (w - 1)
        ry = y0 - 0.5 * (h - 1)
        rho = math.hypot(rx, ry)
        ex = rx / rho if rho > 1e-6 else 1.0
        ey = ry / rho if rho > 1e-6 else 0.0
        txv, tyv = -ey, ex
        u = (dx * ex + dy * ey) / rad
        v = (dx * txv + dy * tyv) / rad
        # Subpixel centering: evaluate at pixel centers (xx, yy) — integer grid
        # already represents pixel centers for integer point coordinates.
        weights = psfmod.sample_atlas_kernel(atlas, field, v, u)  # (ny, nx, 3)
        weights[(v * v + u * u) > 1.0] = 0.0
        sums = weights.reshape(-1, 3).sum(axis=0)
        for ch in range(3):
            if sums[ch] > 1e-12:
                out[ya:yb, xa:xb, ch] += energy[ch] * weights[..., ch] / sums[ch]
    return out


# ---------------------------------------------------------------------------
# Stage 17: MAP silhouette color decomposition & soft-alpha defringing
# ---------------------------------------------------------------------------


def map_defringe(
    rgb: np.ndarray,
    background: np.ndarray,
    fg_mask: np.ndarray,
    lambda_reg: float = 0.05,
    band_radius: int = 3,
    stats_sigma: float = 2.0,
    alpha_smooth_sigma: float = 0.0,
) -> dict[str, np.ndarray]:
    """Solve C_obs = alpha * F + (1 - alpha) * B along the silhouette band.

    1. Definite foreground = ``fg_mask`` eroded by ``band_radius``; local
       foreground color prior ``F_hat`` via normalized Gaussian convolution.
    2. Silhouette band = dilated mask minus eroded mask (+ interior edge).
       ``alpha`` by projection onto ``(F_hat - B)``, clamped to [0, 1].
    3. MAP estimate ``F* = (alpha (C - (1-alpha) B) + lambda F_hat) / (alpha^2 + lambda)``.
    """
    obs = np.maximum(np.asarray(rgb, dtype=np.float64), 0.0)
    bg = np.maximum(np.asarray(background, dtype=np.float64), 0.0)
    mask = np.asarray(fg_mask, dtype=bool)
    h, w = mask.shape
    r = int(max(band_radius, 1))
    struct = np.ones((3, 3), dtype=bool)
    dilated = binary_dilation(mask, structure=struct, iterations=r)
    eroded = ~binary_dilation(~mask, structure=struct, iterations=r)
    # Definite foreground: eroded mask (interior of the silhouette).
    definite = eroded
    if not np.any(definite):
        definite = mask
    # Normalized-convolution prior for local foreground color.
    wdef = definite.astype(np.float64)
    w_blur = gaussian_filter(wdef, sigma=float(stats_sigma), mode="nearest")
    f_hat = np.empty_like(obs)
    for c in range(3):
        num = gaussian_filter(obs[..., c] * wdef, sigma=float(stats_sigma), mode="nearest")
        f_hat[..., c] = num / np.maximum(w_blur, 1e-6)
    fallback = obs[mask].mean(axis=0) if np.any(mask) else obs.reshape(-1, 3).mean(axis=0)
    no_info = w_blur < 1e-3
    if np.any(no_info):
        # Fill regions far from definite foreground with global foreground mean.
        f_hat[no_info] = fallback
    band = dilated & (~eroded)
    diff = f_hat - bg
    denom = (diff * diff).sum(axis=-1) + 1e-8
    alpha_raw = np.clip(((obs - bg) * diff).sum(axis=-1) / denom, 0.0, 1.0)
    alpha = np.zeros((h, w), dtype=np.float64)
    alpha[definite] = 1.0
    alpha[band] = alpha_raw[band]
    if alpha_smooth_sigma > 0.0:
        alpha_s = gaussian_filter(alpha, sigma=float(alpha_smooth_sigma), mode="nearest")
        alpha[band] = alpha_s[band]
    # MAP solve for F in the band (and alpha-weighted everywhere for stability)
    a3 = alpha[..., None]
    lam = float(lambda_reg)
    c_minus = obs - (1.0 - a3) * bg
    f_map = (a3 * c_minus + lam * f_hat) / (a3 * a3 + lam)
    f_map = np.maximum(f_map, 0.0)
    # Definite foreground keeps F_hat smoothing; band uses MAP; outside keeps prior.
    fg_out = f_hat.copy()
    fg_out[band] = f_map[band]
    fg_out[definite] = 0.65 * f_hat[definite] + 0.35 * obs[definite]
    return {"foreground": fg_out, "alpha": alpha, "band": band, "alpha_raw": alpha_raw}


# ---------------------------------------------------------------------------
# Stage 21: cos^4 vignetting + aperture-coupled mechanical vignetting + tint
# ---------------------------------------------------------------------------


def half_diagonal_mm(profile: Mapping[str, Any]) -> float:
    """Sensor half-diagonal in mm (MF 44x33 -> 27.5 mm, FF 36x24 -> 21.63 mm)."""
    if profile.get("format") == "mediumFormat":
        return 0.5 * math.hypot(44.0, 33.0)
    return 0.5 * math.hypot(36.0, 24.0)


def vignetting_map(
    height: int, width: int, profile: Mapping[str, Any], aperture: float | None = None
) -> np.ndarray:
    """Spatial transmission map of Stage 21 (cos^4 + mechanical + glass tint)."""
    fin = profile["finishing"]
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64)
    dx = (xx - 0.5 * (width - 1)) / max(width / 2.0, 1.0)
    dy = (yy - 0.5 * (height - 1)) / max(height / 2.0, 1.0)
    r = np.clip(np.hypot(dx, dy) / math.sqrt(2.0), 0.0, 1.3)  # 1.0 at the frame corner
    half_diag = half_diagonal_mm(profile)
    tan_corner = half_diag / float(profile["physicalFocalLengthMM"])
    cos4 = 1.0 / np.power(1.0 + (r * tan_corner) ** 2, 2.0)
    w_cos4 = float(fin["vignetteCos4Weight"])
    v_cos4 = (1.0 - w_cos4) + w_cos4 * cos4
    n_open = float(profile["physicalMinAperture"])
    n = n_open if aperture is None else float(aperture)
    a_mech = float(np.clip(n_open / n, 0.0, 1.0)) ** 1.5
    v_mech = 1.0 - a_mech * (float(fin["mechanicalVignetteK1"]) * r * r + float(fin["mechanicalVignetteK2"]) * r**4)
    v_mech = np.clip(v_mech, 0.05, 1.0)
    tint = np.asarray(fin["glassTintRGB"], dtype=np.float64)
    return v_cos4[..., None] * v_mech[..., None] * tint[None, None, :]


def apply_vignetting_and_tint(
    image: np.ndarray, lens: str | Path | Mapping[str, Any], aperture: float | None = None
) -> np.ndarray:
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    arr = np.asarray(image, dtype=np.float64)
    h, w = arr.shape[:2]
    return arr * vignetting_map(h, w, prof, aperture=aperture)


# ---------------------------------------------------------------------------
# Stage 22: angular veiling glare
# ---------------------------------------------------------------------------


def apply_veiling_glare(
    image: np.ndarray,
    lens: str | Path | Mapping[str, Any],
    width_px: int | float | None = None,
    angular_fraction: float = 0.035,
) -> np.ndarray:
    """Blur a downsampled linear frame angularly and additively blend veiling glare."""
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    arr = np.asarray(image, dtype=np.float64)
    h, w = arr.shape[:2]
    width = float(w if width_px is None else width_px)
    fin = prof["finishing"]
    strength = float(fin["veilingGlareStrength"])
    streak = float(fin["veilingGlareStreak"])
    if strength <= 0.0:
        return arr.copy()
    angular = max(angular_fraction * width, 0.8)
    # Downsample to a small frame, blur, and upsample (angular glare map).
    ds = max(int(round(width / 96.0)), 1)
    if ds > 1:
        h_d, w_d = max(h // ds, 4), max(w // ds, 4)
        small = _upsample_bilinear_inv(arr, h_d, w_d)
    else:
        small = arr
    sigma = max(angular / max(ds, 1) / 2.2, 0.6)
    glare_iso = np.stack([gaussian_filter(small[..., c], sigma=sigma, mode="nearest") for c in range(3)], axis=-1)
    # Directional streak component (horizontal + vertical 1D blurs)
    if streak > 0.0:
        sy = max(sigma * 3.0, 1.0)
        gx = np.stack([gaussian_filter(small[..., c], sigma=(1.0, sy), mode="nearest") for c in range(3)], axis=-1)
        gy = np.stack([gaussian_filter(small[..., c], sigma=(sy, 1.0), mode="nearest") for c in range(3)], axis=-1)
        glare = (1.0 - streak) * glare_iso + streak * 0.5 * (gx + gy)
    else:
        glare = glare_iso
    if ds > 1:
        glare = _upsample_bilinear(glare, h, w)
    return arr + (0.42 * strength) * glare


def _upsample_bilinear_inv(arr: np.ndarray, out_h: int, out_w: int) -> np.ndarray:
    """Area-ish downsample to ``out_h x out_w`` via bilinear resampling of centers."""
    h, w = arr.shape[:2]
    yc = (np.arange(out_h, dtype=np.float64) + 0.5) * (h / float(out_h)) - 0.5
    xc = (np.arange(out_w, dtype=np.float64) + 0.5) * (w / float(out_w)) - 0.5
    yy, xx = np.meshgrid(yc, xc, indexing="ij")
    if arr.ndim == 3:
        return np.stack([map_coordinates(arr[..., c], [yy, xx], order=1, mode="nearest") for c in range(arr.shape[2])], axis=-1)
    return map_coordinates(arr, [yy, xx], order=1, mode="nearest")


# ---------------------------------------------------------------------------
# Stage 23: Brown-Conrady distortion LUT + bicubic warp
# ---------------------------------------------------------------------------


def build_distortion_lut(
    width: int, height: int, k1: float, k2: float, iterations: int = 8
) -> np.ndarray:
    """Precompute an ``(H, W, 2)`` float32 source-coordinate LUT for Stage 23.

    Distorted radius follows ``r' = r (1 + k1 r^2 + k2 r^4)`` where ``r`` is
    normalized by the frame half-diagonal (corner = 1.0). For each destination
    pixel the LUT stores the source coordinate obtained by inverting that
    radial mapping with Newton iterations. ``k1 < 0`` is barrel distortion.
    """
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64)
    cx, cy = 0.5 * (width - 1), 0.5 * (height - 1)
    half_diag = math.hypot(0.5 * width, 0.5 * height)
    dx = xx - cx
    dy = yy - cy
    rd = np.hypot(dx, dy) / half_diag
    rs = rd.copy()
    for _ in range(int(iterations)):
        f = rs * (1.0 + k1 * rs**2 + k2 * rs**4) - rd
        df = 1.0 + 3.0 * k1 * rs**2 + 5.0 * k2 * rs**4
        rs = rs - f / np.where(np.abs(df) > 1e-6, df, 1e-6)
        rs = np.clip(rs, 0.0, 4.0)
    scale = np.where(rd > 1e-9, rs / np.maximum(rd, 1e-9), 1.0)
    src_x = cx + dx * scale
    src_y = cy + dy * scale
    lut = np.stack([src_x, src_y], axis=-1).astype(np.float32)
    return lut


def apply_distortion_warp(
    image: np.ndarray, lut: np.ndarray, order: int = 3, mode: str = "nearest"
) -> np.ndarray:
    """Warp an image through a source-coordinate LUT with bicubic (order=3) sampling."""
    arr = np.asarray(image, dtype=np.float64)
    xs = lut[..., 0].astype(np.float64)
    ys = lut[..., 1].astype(np.float64)
    if arr.ndim == 2:
        return map_coordinates(arr, [ys, xs], order=order, mode=mode)
    return np.stack(
        [map_coordinates(arr[..., c], [ys, xs], order=order, mode=mode) for c in range(arr.shape[2])],
        axis=-1,
    )


# ---------------------------------------------------------------------------
# Full 23-stage pipeline orchestration
# ---------------------------------------------------------------------------


def _srgb_oetf(linear: np.ndarray) -> np.ndarray:
    x = np.clip(np.asarray(linear, dtype=np.float64), 0.0, 1.0)
    return np.where(x <= 0.0031308, 12.92 * x, 1.055 * np.power(x, 1.0 / 2.4) - 0.055)


@dataclass
class OpticalRenderConfig:
    aperture: float | None = None            # physical f-number (None = open stop)
    focus_m: float | None = None             # manual metric focus plane (None = tap median)
    focus_xy: tuple[int, int] | None = None  # tap coordinate (None = scene default)
    bg_samples: int = 448
    fg_samples: int = 384
    rl_iterations: int = 4
    atlas_cell: int = ATLAS_CELL_SIZE
    atlas_pupil_samples: int | None = None
    mip_levels: int = 6
    max_coc_fraction: float = 0.14
    defringe_band_px: int = 3
    defringe_lambda: float = 0.05
    inpainting_iterations: int = 48
    layer_bg_threshold: float = 0.5
    layer_jump_threshold: float = 1.5
    max_layers: int = 4
    apply_glare: bool = True
    apply_distortion: bool = True
    specular_abs_threshold: float = 2.2
    specular_rel_threshold: float = 3.0
    verbose: bool = False


def render_optical_23(
    linear_rgb: np.ndarray,
    depth_m: np.ndarray,
    lens: str | Path | Mapping[str, Any] = "hc_150_f32",
    config: OpticalRenderConfig | None = None,
) -> dict[str, Any]:
    """Execute the full reference pipeline (Stages 3-23; 1-2 are synthetic GT).

    Returns a dict with the final linear image (``linear``), display-encoded
    preview (``display``), CoC maps, inpainted background, gather intermediates
    and per-stage metadata. All arrays are finite.
    """
    cfg = config or OpticalRenderConfig()
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    rgb = np.maximum(np.asarray(linear_rgb, dtype=np.float64), 0.0)
    depth = np.asarray(depth_m, dtype=np.float64)
    h, w = rgb.shape[:2]
    t_start = time.time()

    def _log(msg: str) -> None:
        if cfg.verbose:
            print(f"[optical_23 +{time.time() - t_start:5.1f}s] {msg}", flush=True)

    # --- Stage 6: focus plane ------------------------------------------------
    if cfg.focus_m is not None:
        z_focus = float(cfg.focus_m)
    else:
        fx, fy = cfg.focus_xy if cfg.focus_xy is not None else (w // 2, h // 2)
        z_focus = median_focus_distance(depth, int(fx), int(fy), radius=3)
    _log(f"lens={prof['id']} aperture={cfg.aperture or prof['physicalMinAperture']} z_focus={z_focus:.3f} m")

    # --- Stage 7: dual-sign 13x8 RGB PSF atlases ----------------------------
    atlases = bake_dual_sign_atlases(
        prof, aperture=cfg.aperture, cell_size=cfg.atlas_cell,
        cols=ATLAS_COLS, rows=ATLAS_ROWS, pupil_samples=cfg.atlas_pupil_samples,
    )
    _log(f"baked atlases front/rear {atlases['front'].shape}")

    # --- Stage 8: guided inverse-depth refinement + signed CoC --------------
    coc_px, inv_refined, depth_refined = refine_coc_map(
        rgb, depth, z_focus, prof, width_px=w, aperture=cfg.aperture
    )
    _log(
        f"CoC px range [{coc_px.min():.1f}, {coc_px.max():.1f}] "
        f"(bg max {coc_px[coc_px > 0].max() if np.any(coc_px > 0) else 0:.1f}, fg min {coc_px[coc_px < 0].min() if np.any(coc_px < 0) else 0:.1f})"
    )

    # --- Stage 9: tile max-PSF bounds ----------------------------------------
    bounds = tile_max_psf_bounds(coc_px, tile=16, dilate=1)

    # --- Stages 10-11: foreground mask + structure-tensor Pull-Push inpaint --
    fg_core = coc_px < -cfg.layer_bg_threshold
    # Dilate the foreground mask by 3 px so antialiased silhouettes, handle/cap
    # fringes and guided-CoC transition pixels are all replaced cleanly.
    bg_hole = binary_dilation(fg_core, structure=np.ones((3, 3), dtype=bool), iterations=3)
    inpaint = inpaint_pull_push(
        rgb, bg_hole, method="structure", iterations=cfg.inpainting_iterations
    )
    bg_inpainted = inpaint["filled"]
    _log(f"inpainted background ({int(bg_hole.sum())} hole px, {inpaint['method']})")

    # --- Stages 12 & 13: background speculars + mip pyramid ------------------
    bg_points = extract_specular_points(
        rgb, coc_px, sign="background",
        abs_threshold=cfg.specular_abs_threshold, relative_threshold=cfg.specular_rel_threshold,
    )
    bg_diffuse = remove_speculars(bg_inpainted, bg_points, radius=3)
    bg_mips = build_mip_pyramid(bg_diffuse, levels=cfg.mip_levels)
    _log(f"bg speculars={len(bg_points)} mip levels={len(bg_mips)}")

    # Background CoC map: negative-CoC (fg) pixels take the nearest bg CoC so
    # revealed background under translucent foreground keeps its blur.
    bg_valid_coc = coc_px > cfg.layer_bg_threshold
    if np.any(bg_valid_coc):
        inds = distance_transform_edt(~bg_valid_coc, return_distances=False, return_indices=True)
        coc_bg_map = coc_px[inds[0], inds[1]]
    else:
        coc_bg_map = np.zeros_like(coc_px)
    max_coc_px = cfg.max_coc_fraction * float(max(w, h))

    # --- Stage 15: 448-sample background PSF gather --------------------------
    bg_gather = psf_gather(
        bg_diffuse, coc_bg_map, atlases["rear"], samples=cfg.bg_samples,
        mip_pyramid=bg_mips, max_coc_px=max_coc_px,
    )
    _log(f"background gather ({cfg.bg_samples} samples)")
    # --- Stage 16: RL deconvolution + full-res RGB bokeh ball splats ---------
    bg_points_ref = refine_specular_points(
        bg_diffuse, bg_points, iterations=cfg.rl_iterations, native_sigma_px=0.9, patch_radius=5
    )
    bg_with_spec = splat_bokeh_balls(
        bg_gather, bg_points_ref, atlases["rear"], sign="rear",
        frame_wh=(w, h), max_radius_px=0.18 * float(max(w, h)),
    )
    _log("bg specular RL + splat")

    # --- Stage 14: discontinuity-only 4-layer foreground split ---------------
    partition = partition_foreground_layers(
        coc_px, bg_threshold=cfg.layer_bg_threshold, jump_threshold=cfg.layer_jump_threshold,
        max_layers=cfg.max_layers,
    )
    layers = partition["layers"]
    _log(f"foreground layers={len(layers)} centers={[round(float(l['coc_center']),1) for l in layers]}")

    # --- Stages 17-20: far-to-near foreground defringe, gather, splat, over --
    comp = bg_with_spec.copy()
    layer_logs: list[dict[str, Any]] = []
    center_y, center_x = 0.5 * (h - 1), 0.5 * (w - 1)
    for layer in layers:
        mask = layer["mask"]
        coc_center = float(layer["coc_center"])  # negative
        radius_px = min(abs(coc_center) * 0.5, max_coc_px * 0.5)
        # Stage 17: MAP silhouette color decomposition + soft alpha
        df = map_defringe(
            rgb, bg_inpainted, mask, lambda_reg=cfg.defringe_lambda, band_radius=cfg.defringe_band_px
        )
        fg_clean = df["foreground"]
        alpha = df["alpha"]
        # MAP defringe already extends the local foreground prior F_hat outside
        # the silhouette; clean the thin ring just outside the soft band so the
        # gather never samples background color mixed into the layer edge.
        support_radius = int(math.ceil(radius_px * 1.02)) + 2
        alpha_on = alpha > 0.01
        support = binary_dilation(alpha_on, iterations=max(support_radius, 2))
        behind_hole = binary_dilation(alpha_on, iterations=2) & (alpha < 0.5)
        if np.any(behind_hole) and np.any(alpha_on):
            fg_filled = inpaint_pull_push(fg_clean, behind_hole, method="structure", iterations=12)["filled"]
        else:
            fg_filled = fg_clean
        # Outside the dilated support, keep a neutral extension (not gathered).
        fg_filled = np.where(support[..., None], fg_filled, fg_clean)
        coc_layer_map = np.full((h, w), coc_center, dtype=np.float64)
        premul = fg_filled * alpha[..., None]
        premul_mips = build_mip_pyramid(premul, levels=cfg.mip_levels)
        alpha_mips = build_mip_pyramid(alpha, levels=cfg.mip_levels)
        g_premul = psf_gather(
            premul, coc_layer_map, atlases["front"], samples=cfg.fg_samples,
            mip_pyramid=premul_mips, support=support, outside_value=0.0, max_coc_px=max_coc_px,
        )
        g_alpha = psf_gather(
            alpha, coc_layer_map, atlases["front"], samples=cfg.fg_samples,
            mip_pyramid=alpha_mips, support=support, outside_value=0.0, max_coc_px=max_coc_px,
        )
        # Stages 18 & 20: foreground speculars for this layer
        coc_for_spec = np.where(binary_dilation(mask, iterations=1), coc_px, 0.0)
        fg_pts = extract_specular_points(
            rgb, coc_for_spec, sign="foreground",
            abs_threshold=cfg.specular_abs_threshold, relative_threshold=cfg.specular_rel_threshold,
        )
        fg_pts_ref = refine_specular_points(
            rgb, fg_pts, iterations=cfg.rl_iterations, native_sigma_px=0.9, patch_radius=5
        )
        if len(fg_pts_ref) > 0:
            g_premul = splat_bokeh_balls(
                g_premul, fg_pts_ref, atlases["front"], sign="front",
                frame_wh=(w, h), max_radius_px=0.18 * float(max(w, h)),
            )
        # Stage 19: premultiplied "over" composition, far -> near
        comp = g_premul + (1.0 - np.clip(g_alpha, 0.0, 1.0))[..., None] * comp
        layer_logs.append(
            {
                "index": layer["index"],
                "coc_center": coc_center,
                "coverage": layer["coverage"],
                "speculars": len(fg_pts_ref),
                "support_px": int(support.sum()),
            }
        )
        _log(
            f"layer L{layer['index']} coc={coc_center:.1f}px cover={layer['coverage'] * 100:.1f}% "
            f"speculars={len(fg_pts_ref)} support={int(support.sum())}"
        )

    # --- Stage 21: vignetting + glass tint -----------------------------------
    finished = apply_vignetting_and_tint(comp, prof, aperture=cfg.aperture)
    # --- Stage 22: veiling glare ---------------------------------------------
    if cfg.apply_glare:
        finished = apply_veiling_glare(finished, prof, width_px=w)
    # --- Stage 23: distortion LUT bicubic warp -------------------------------
    if cfg.apply_distortion:
        fin = prof["finishing"]
        lut = build_distortion_lut(w, h, float(fin["distortionK1"]), float(fin["distortionK2"]))
        finished = apply_distortion_warp(finished, lut, order=3, mode="nearest")

    finished = np.nan_to_num(finished, nan=0.0, posinf=0.0, neginf=0.0)
    display = _srgb_oetf(finished)
    _log("done")
    return {
        "linear": finished.astype(np.float32),
        "display": display.astype(np.float32),
        "coc_px": coc_px,
        "coc_bg_map": coc_bg_map,
        "depth_refined_m": depth_refined,
        "bg_inpainted": bg_inpainted,
        "bg_diffuse": bg_diffuse,
        "bg_gather": bg_gather,
        "bg_with_spec": bg_with_spec,
        "fg_mask": fg_core,
        "atlas_shapes": {k: v.shape for k, v in atlases.items()},
        "bounds": bounds,
        "partition": partition,
        "layers": layers,
        "layer_logs": layer_logs,
        "bg_speculars": bg_points_ref,
        "z_focus_m": z_focus,
        "config": cfg,
        "lens_id": prof["id"],
    }


# ---------------------------------------------------------------------------
# Demo contact sheet
# ---------------------------------------------------------------------------

_COLOR_FONT_REGULAR = ("C:/Windows/Fonts/segoeui.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")
_COLOR_FONT_BOLD = ("C:/Windows/Fonts/segoeuib.ttf", "C:/Windows/Fonts/seguisb.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf")
_COLOR_FONT_MONO = ("C:/Windows/Fonts/consola.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf")


def _demo_font(size: int, bold: bool = False, mono: bool = False):
    from PIL import ImageFont

    cands = _COLOR_FONT_MONO if mono else (_COLOR_FONT_BOLD if bold else _COLOR_FONT_REGULAR)
    for cand in list(cands) + list(_COLOR_FONT_REGULAR):
        if Path(cand).exists():
            return ImageFont.truetype(cand, size=size)
    return ImageFont.load_default()


def _signed_coc_colormap(coc_px: np.ndarray) -> np.ndarray:
    """Diverging display colormap for the signed CoC map: blue < 0 < amber."""
    c = np.asarray(coc_px, dtype=np.float64)
    scale = max(float(np.percentile(np.abs(c), 99.0)), 1e-3)
    t = np.clip(c / scale, -1.0, 1.0)[..., None]
    neg_col = np.array([0.18, 0.52, 1.00])
    pos_col = np.array([1.00, 0.62, 0.12])
    neutral = np.array([0.035, 0.038, 0.048])
    rgb = np.where(t < 0, neutral + (-t) * (neg_col - neutral), neutral + t * (pos_col - neutral))
    # add subtle contour lines every ~0.25 scale
    mag = np.abs(np.clip(c / scale, -1.0, 1.0))
    grid = np.abs(((mag * 4.0) % 1.0) - 0.5)
    lines = np.clip(1.0 - grid * 22.0, 0.0, 1.0) * (mag > 0.03)
    rgb = np.clip(rgb + lines[..., None] * 0.10, 0.0, 1.0)
    return rgb


def render_optical_23_demo(
    output_path: str | Path | None = None,
    width: int = 384,
    height: int = 288,
    lens_id: str = "hc_150_f32",
    bg_samples: int = 448,
    fg_samples: int = 384,
    verbose: bool = False,
) -> Path:
    """Render the 4-panel synthetic sanity demo PNG (sharp / CoC / inpaint / final)."""
    from PIL import Image, ImageDraw

    out_path = Path(output_path) if output_path else CHART_DIR / "optical_23_demo.png"
    out_path.parent.mkdir(parents=True, exist_ok=True)

    scene = make_synthetic_optical_scene(width, height, lens_id)
    cfg = OpticalRenderConfig(
        focus_xy=scene.focus_xy, bg_samples=bg_samples, fg_samples=fg_samples, verbose=verbose
    )
    t0 = time.time()
    res = render_optical_23(scene.linear_rgb, scene.depth_m, lens_id, cfg)
    elapsed = time.time() - t0

    sharp_display = _srgb_oetf(scene.linear_rgb)
    coc_vis = _signed_coc_colormap(res["coc_px"])
    bg_display = _srgb_oetf(np.clip(res["bg_inpainted"], 0.0, None))
    final_display = res["display"]

    prof = load_lens(lens_id)
    panels = [
        (
            "1 · Sharp Input",
            ["Linear scene -> sRGB preview", "Sharp ring (focus), lantern, branch, diagonal neon line, 8 point lights"],
            sharp_display,
        ),
        (
            "2 · Signed CoC (px)",
            [
                f"z_f = {res['z_focus_m']:.2f} m (tap on ring)  ·  blue = front < 0  ·  amber = rear > 0",
                f"CoC range {res['coc_px'].min():.1f} .. {res['coc_px'].max():.1f} px",
            ],
            coc_vis,
        ),
        (
            "3 · Structure-Tensor Pull-Push Background",
            ["Stages 10-11: foreground removed & inpainted", "Diagonal straight lines stay coherent across the masked holes"],
            bg_display,
        ),
        (
            "4 · Final 23-Stage Render",
            [
                f"{prof['displayName']} @ f/{prof['physicalMinAperture']:.1f}  ·  {bg_samples}/{fg_samples} samples  ·  {len(res['layers'])} fg layers  ·  {len(res['bg_speculars'])} bg speculars",
                "Back bokeh gather + RL splats -> front layers (defringe, see-through, splats) -> vignette, glare, distortion",
            ],
            final_display,
        ),
    ]

    pad = 26
    gap = 18
    header_h = 92
    cap_h = 48
    pw, ph = width, height
    canvas_w = pad * 2 + 2 * pw + gap
    canvas_h = header_h + 2 * (ph + cap_h) + gap + pad + 26
    obsidian = (9, 9, 11)
    white = (245, 245, 247)
    secondary = (158, 162, 172)
    amber = (245, 166, 35)
    canvas = Image.new("RGB", (canvas_w, canvas_h), obsidian)
    draw = ImageDraw.Draw(canvas)
    draw.text((pad, 18), "CineGlass 23-Stage Optical Reference - Synthetic Still Life", font=_demo_font(28, bold=True), fill=white)
    draw.text(
        (pad, 57),
        "PSF atlases -> signed CoC -> structure-tensor Pull-Push -> 448-sample bg gather + RL splats -> fg defringe + 384-sample sees -> vignette, glare, distortion LUT",
        font=_demo_font(10),
        fill=secondary,
    )

    font_cap = _demo_font(11, mono=True)
    for i, (title, caption_lines, rgb) in enumerate(panels):
        col, row = i % 2, i // 2
        x0 = pad + col * (pw + gap)
        y0 = header_h + row * (ph + cap_h + gap)
        arr8 = (np.clip(rgb, 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)
        canvas.paste(Image.fromarray(arr8, mode="RGB"), (x0, y0))
        draw.rectangle([x0 - 1, y0 - 1, x0 + pw, y0 + ph], outline=(44, 46, 54), width=1)
        draw.text((x0, y0 + ph + 7), title, font=_demo_font(17, bold=True), fill=amber if i == 3 else white)
        for j, line in enumerate(caption_lines[:2]):
            if draw.textlength(line, font=font_cap) <= pw - 2:
                draw.text((x0, y0 + ph + 29 + j * 14), line, font=font_cap, fill=secondary)

    footer = (
        f"lens {res['lens_id']}  |  atlas {res['atlas_shapes']['rear']}  |  bg speculars {len(res['bg_speculars'])}  |  fg layers {[l['index'] for l in res['layers']]}  |  "
        f"z_f {res['z_focus_m']:.2f} m  |  CoC {res['coc_px'].min():.1f}..{res['coc_px'].max():.1f} px  |  render {elapsed:.1f} s  |  all outputs finite"
    )
    draw.text((pad, canvas_h - 24), footer, font=_demo_font(11, mono=True), fill=(132, 136, 148))
    canvas.save(out_path, format="PNG", optimize=True)
    return out_path


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Render the 23-stage optical reference demo.")
    parser.add_argument("--out", default=None)
    parser.add_argument("--width", type=int, default=384)
    parser.add_argument("--height", type=int, default=288)
    parser.add_argument("--lens", default="hc_150_f32")
    parser.add_argument("--bg-samples", type=int, default=448)
    parser.add_argument("--fg-samples", type=int, default=384)
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args(argv)
    path = render_optical_23_demo(
        args.out, args.width, args.height, args.lens, args.bg_samples, args.fg_samples, args.verbose
    )
    print(f"Wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
