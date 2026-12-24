"""Export deterministic golden parity vectors for CineGlass Stages 4-6.

Writes ``Tests/PythonReference/golden_vectors/golden_parity_v1.json`` with
exact input/output fixtures shared by the Python golden reference and the
future Swift/Metal parity tests (``FilmV2ColorMathTests``, ``CoCAndPSFTests``,
``DepthTilingMathTests``):

* ``filmV2`` - per-stage deterministic fixtures (CAT16, Virtual Exposure,
  Halation, Negative + DIR, 2383 / 3513 Print, Print Dye Fade, Viewing, Oklab
  Hunt, Dye Export, negative curve samples), four full deterministic stock
  renders on a tiny fixture image (grain disabled, PSNR > 45 dB parity target),
  and a deterministic grain reference patch.
* ``optical`` - Stage 8 signed CoC across all six lenses, exact 1/40
  magnification center bokeh ratios, canonical 49x49 front/rear PSF radial
  profiles + moments for three field heights per lens, aperture stop-down
  diagnostics, a Huber IRLS fixture, and the CoC formula spot-check.

Run ``python Tests/PythonReference/export_golden_vectors.py`` to regenerate;
``pytest`` verifies the checked-in file still matches live execution.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from pathlib import Path
from typing import Any, Mapping, Sequence

import numpy as np

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import ref_film_v2 as film  # noqa: E402
import ref_optical_23 as opt  # noqa: E402
import render_psf_chart as psf  # noqa: E402

GOLDEN_DIR = HERE / "golden_vectors"
GOLDEN_PATH = GOLDEN_DIR / "golden_parity_v1.json"
GOLDEN_VERSION = "1.0"

SCENE_D65_XY = [0.3127, 0.3290]
STOCK_IDS = [
    "vision3_500t_2383",
    "vision3_250d_2383",
    "vision3_500t_3513",
    "archival_faded_print",
]
PSF_FIELDS = [0.0, 0.5, 0.97]
RADIAL_BINS = 18
AXIS_SAMPLES = 10


# ---------------------------------------------------------------------------
# Rounding helpers (keep the JSON compact and deterministic)
# ---------------------------------------------------------------------------


def _r(value: Any, nd: int = 6) -> Any:
    if isinstance(value, (np.floating, float, int, np.integer)) and not isinstance(value, bool):
        v = float(value)
        if not math.isfinite(v):
            return None
        out = round(v, nd)
        return 0.0 if out == 0.0 else out
    if isinstance(value, np.ndarray):
        return _r(value.tolist(), nd)
    if isinstance(value, (list, tuple)):
        return [_r(v, nd) for v in value]
    if isinstance(value, dict):
        return {k: _r(v, nd) for k, v in value.items()}
    return value


# ---------------------------------------------------------------------------
# Film V2 fixtures
# ---------------------------------------------------------------------------


def _fixture_cat16_input() -> np.ndarray:
    return np.array(
        [
            [[0.02, 0.02, 0.02], [0.18, 0.18, 0.18], [0.5, 0.5, 0.5], [1.0, 1.0, 1.0]],
            [[0.6, 0.15, 0.05], [0.05, 0.5, 0.1], [0.07, 0.12, 0.65], [0.8, 0.6, 0.25]],
            [[0.3, 0.3, 0.32], [0.02, 0.4, 0.45], [0.9, 0.1, 0.5], [0.35, 0.75, 0.95]],
        ],
        dtype=np.float64,
    )


def _fixture_virtual_exposure_input() -> np.ndarray:
    vals = np.array(
        [
            [[0.02, 0.03, 0.04], [0.18, 0.18, 0.18], [0.8, 0.6, 0.4], [0.995, 0.995, 0.995]],
            [[1.0, 1.0, 1.0], [1.05, 0.9, 0.8], [3.5, 2.8, 2.0], [20.0, 12.0, 6.0]],
            [[48.0, 48.0, 48.0], [0.0, 0.5, 1.2], [6.0, 0.2, 0.1], [2.0, 4.0, 9.0]],
        ],
        dtype=np.float64,
    )
    return vals


def _fixture_halation_input(height: int = 20, width: int = 32) -> np.ndarray:
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64)
    img = np.zeros((height, width, 3), dtype=np.float64)
    img[:] = np.array([0.02, 0.025, 0.035])
    img += (0.02 * yy / height)[..., None] * np.array([0.06, 0.04, 0.03])
    # Tungsten-like bright bulb near the center
    d2 = (xx - 0.56 * width) ** 2 + (yy - 0.48 * height) ** 2
    img += np.exp(-d2 / (2.0**2))[..., None] * np.array([14.0, 9.0, 4.2])
    # Cool LED + a sub-threshold warm patch
    d2b = (xx - 0.25 * width) ** 2 + (yy - 0.62 * height) ** 2
    img += np.exp(-d2b / (1.6**2))[..., None] * np.array([1.2, 4.0, 9.0])
    img[14:17, 6:10] = np.array([0.70, 0.45, 0.20])
    return img


def _fixture_exposure_patch(rows: int = 8, cols: int = 8) -> np.ndarray:
    """8x8x3 linear exposure fixture spanning deep shadow to overexposed."""
    rng = np.random.default_rng(20240607)
    tints = np.array(
        [
            [1.0, 1.0, 1.0],
            [1.15, 0.95, 0.80],
            [0.82, 1.0, 1.15],
            [0.90, 1.10, 0.85],
            [1.12, 0.82, 0.78],
            [0.85, 0.90, 1.18],
            [1.0, 1.0, 1.0],
            [1.05, 0.98, 0.92],
        ],
        dtype=np.float64,
    )
    ev = np.array([-6.5, -4.5, -3.0, -1.8, -0.6, 0.4, 1.6, 3.0])
    patch = np.empty((rows, cols, 3), dtype=np.float64)
    for r in range(rows):
        for c in range(cols):
            e = 0.18 * (2.0 ** (ev[c] + 0.15 * (r - 3.5)))
            patch[r, c] = e * tints[r] * (1.0 + 0.02 * (c - 3.5))
    # small deterministic texture so halation/DIR see gradients
    patch *= 1.0 + 0.015 * np.sin(np.arange(rows * cols * 3).reshape(rows, cols, 3) * 0.7 + rng.uniform(0, 0.2))
    return np.maximum(patch, 0.0)


def _fixture_density_patch(rows: int = 8, cols: int = 8) -> np.ndarray:
    """8x8x3 negative-density fixture spanning 0.25 .. 2.45 with channel tilts."""
    base = np.linspace(0.25, 2.45, cols)[None, :, None] + np.linspace(-0.18, 0.18, rows)[:, None, None]
    chan = np.array([0.00, 0.035, -0.025])[None, None, :]
    wave = 0.06 * np.sin(np.arange(rows * cols).reshape(rows, cols) * 0.55)
    return base + chan + wave[..., None]


def _fixture_transmittance_patch(rows: int = 16, cols: int = 16) -> np.ndarray:
    yy, xx = np.mgrid[0:rows, 0:cols].astype(np.float64)
    t = 0.05 + 0.9 * (xx / (cols - 1)) * (0.55 + 0.45 * yy / (rows - 1))
    img = np.stack([t, t * (0.72 + 0.2 * yy / rows), t * (0.55 + 0.3 * (1 - xx / cols))], axis=-1)
    img += np.exp(-(((xx - 10.0) / 1.7) ** 2 + ((yy - 5.0) / 1.5) ** 2))[..., None] * np.array([0.85, 0.75, 0.6])
    return np.clip(img, 0.0, 1.5)


def _fixture_oop_colors() -> np.ndarray:
    """10 display-linear colors from nearly black to bright saturated."""
    return np.array(
        [
            [[0.010, 0.010, 0.012]],
            [[0.030, 0.040, 0.060]],
            [[0.080, 0.030, 0.020]],
            [[0.150, 0.060, 0.040]],
            [[0.180, 0.180, 0.180]],
            [[0.350, 0.120, 0.060]],
            [[0.150, 0.350, 0.120]],
            [[0.100, 0.200, 0.550]],
            [[0.620, 0.420, 0.200]],
            [[0.800, 0.800, 0.800]],
        ],
        dtype=np.float64,
    )


def _fixture_stock_image(rows: int = 8, cols: int = 12) -> np.ndarray:
    """Small deterministic 8x12x3 input image for full-pipeline parity."""
    tints = np.array(
        [
            [1.0, 1.0, 1.0],
            [1.20, 1.00, 0.78],
            [0.80, 1.00, 1.20],
            [1.15, 0.78, 0.68],
            [0.72, 1.10, 0.78],
            [0.80, 0.86, 1.22],
            [1.05, 0.92, 0.62],
            [0.92, 1.05, 0.95],
            [1.10, 0.60, 0.45],
            [0.55, 0.75, 1.05],
            [1.0, 1.0, 1.0],
            [0.95, 0.90, 0.82],
        ],
        dtype=np.float64,
    )
    ev = np.array([-5.0, -4.0, -3.0, -2.0, -1.25, -0.6, 0.0, 0.55, 1.25, 2.1, 3.0, 4.5])
    img = np.empty((rows, cols, 3), dtype=np.float64)
    for r in range(rows):
        for c in range(cols):
            e = 0.18 * (2.0 ** (ev[r] + 0.12 * math.sin(c * 0.9 + r * 0.4)))
            tint = tints[c] if r < rows - 1 else np.array([1.0, 1.0, 1.0])
            img[r, c] = e * tint
    # bright specular highlight cell for halation parity
    img[0, cols - 1] = np.array([18.0, 12.0, 5.5])
    img[1, cols - 1] = np.array([2.2, 2.0, 1.8])
    return img


def _fixture_grain_density() -> np.ndarray:
    cols = np.linspace(0.30, 2.20, 8)
    base = np.broadcast_to(cols[None, :, None], (8, 8, 3)).copy()
    base[..., 1] += 0.10
    base[..., 2] -= 0.08
    return base


def build_film_fixtures() -> dict[str, Any]:
    """Build every deterministic Film V2 fixture."""
    stock_500t = film.load_film_stock("vision3_500t_2383")
    stock_arch = film.load_film_stock("archival_faded_print")
    out: dict[str, Any] = {}

    # --- CAT16 ---------------------------------------------------------------
    cat_in = _fixture_cat16_input()
    cat_matrix, cat_degree = film.cat16_matrix(
        SCENE_D65_XY, 3200.0, float(stock_500t["cat16DegreeFactor"]), 62.0
    )
    cat_out = film.apply_cat16(
        cat_in, SCENE_D65_XY, 3200.0, float(stock_500t["cat16DegreeFactor"]), 62.0
    )
    out["cat16"] = {
        "description": "CAT16 incomplete adaptation D65 scene white -> 3200K film balance, degree scaled by stock cat16DegreeFactor",
        "scene_xy": SCENE_D65_XY,
        "balance_kelvin": 3200.0,
        "degree_factor": float(stock_500t["cat16DegreeFactor"]),
        "adapting_luminance": 62.0,
        "degree_d": _r(cat_degree, 6),
        "matrix3x3_rowmajor": _r(cat_matrix, 8),
        "input_linear_rgb": _r(cat_in, 6),
        "output_linear_rgb": _r(cat_out, 6),
        "neutral_match_kelvin": 5500.0,
        "neutral_match_output_rgb": _r(
            film.apply_cat16(np.array([[0.05, 0.05, 0.05], [0.18, 0.18, 0.18], [0.7, 0.7, 0.7]]),
                             film.cct_to_xy(5500.0), 5500.0, 0.7, 50.0),
            8,
        ),
    }

    # --- Sensor clip neutralization + virtual exposure -----------------------
    clip_cfg = stock_500t["sensor"]
    ve_in = _fixture_virtual_exposure_input()
    neutralized = film.neutralize_sensor_clip(
        ve_in, float(clip_cfg["clipLevel"]), float(clip_cfg["neutralizeStrength"])
    )
    ve_out = film.apply_virtual_exposure(
        neutralized, 0.7, float(clip_cfg["clipLevel"]), float(clip_cfg["clipExtensionHeadroom"])
    )
    out["virtual_exposure"] = {
        "description": "Sensor clip neutralization + linear re-exposure (2^+0.7 EV) + smooth rational clip extension",
        "delta_ev": 0.7,
        "clip_level": float(clip_cfg["clipLevel"]),
        "neutralize_strength": float(clip_cfg["neutralizeStrength"]),
        "headroom": float(clip_cfg["clipExtensionHeadroom"]),
        "input_linear_rgb": _r(ve_in, 6),
        "output_neutralized_rgb": _r(neutralized, 6),
        "output_exposed_rgb": _r(ve_out, 6),
    }

    # --- Halation ------------------------------------------------------------
    hal_cfg = dict(stock_500t["halation"])
    hal_in = _fixture_halation_input()
    hal_out = film.apply_halation(hal_in, hal_cfg, width_px=hal_in.shape[1])
    out["halation"] = {
        "description": "Scene-linear red/orange halation, 70/30 wide+core radial PSF scaled by frame width",
        "halation_cfg": _r(hal_cfg, 6),
        "width_px": int(hal_in.shape[1]),
        "height_px": int(hal_in.shape[0]),
        "input_linear_rgb": _r(hal_in, 6),
        "output_linear_rgb": _r(hal_out, 6),
    }

    # --- Negative curve samples ----------------------------------------------
    neg_cfg = dict(stock_500t["negativeCurve"])
    log_e = np.linspace(-4.0, 2.0, 25)
    log_e_ref = math.log10(film.MID_GRAY)
    curve_d = film.negative_hd_density(
        log_e, float(neg_cfg["gammaRGB"][1]), float(neg_cfg["dMinRGB"][1]), float(neg_cfg["dMaxRGB"][1]), log_e_ref
    )
    curve_slope = film.negative_logistic_slope(
        log_e, float(neg_cfg["gammaRGB"][1]), float(neg_cfg["dMinRGB"][1]), float(neg_cfg["dMaxRGB"][1]), log_e_ref
    )
    out["negative_curve_samples"] = {
        "description": "Green-layer logistic H&D curve, k = 4 gamma / (dMax - dMin), slope at logERef = 0.60",
        "logE": _r(log_e, 6),
        "gamma": 0.60,
        "dMin": float(neg_cfg["dMinRGB"][1]),
        "dMax": float(neg_cfg["dMaxRGB"][1]),
        "logERef": _r(log_e_ref, 8),
        "output_density": _r(curve_d, 6),
        "output_slope": _r(curve_slope, 6),
    }

    # --- Negative + DIR ------------------------------------------------------
    exp_patch = _fixture_exposure_patch()
    neg_density = film.negative_curve(exp_patch, neg_cfg)
    dir_cfg = dict(stock_500t["dirCoupler"])
    neg_dir = film.apply_dir_couplers(neg_density, dir_cfg, neg_cfg)
    out["negative_dir"] = {
        "description": "Per-layer negative H&D curves + DIR edge adjacency + density-dependent 3x3 interlayer coupling",
        "negativeCurve_cfg": _r(neg_cfg, 6),
        "dirCoupler_cfg": _r(dir_cfg, 6),
        "input_exposure_rgb": _r(exp_patch, 6),
        "output_neg_density_before_dir_rgb": _r(neg_density, 6),
        "output_neg_density_after_dir_rgb": _r(neg_dir, 6),
    }

    # --- Print stage 2383 & 3513 --------------------------------------------
    density_patch = _fixture_density_patch()
    for fam, key in (("kodak2383", "print_2383"), ("fuji3513", "print_3513")):
        pc = film.load_print_stock(fam)
        d_print = film.print_density(density_patch, pc, printer_lights=(25, 25, 25), contrast=1.0)
        t_print = film.print_transmittance(d_print)
        d_print_26 = film.print_density(density_patch, pc, printer_lights=(26, 24, 27), contrast=1.0)
        out[key] = {
            "description": f"{pc['name']} positive-working print curve: D_print = dMin + (dMax-dMin) sigmoid(k u)",
            "printStock_cfg": _r(pc, 6),
            "printer_lights_rgb": [25, 25, 25],
            "contrast": 1.0,
            "input_neg_density_rgb": _r(density_patch, 6),
            "output_print_density_rgb": _r(d_print, 6),
            "output_transmittance_rgb": _r(t_print, 7),
            "printer_lights_alt_rgb": [26, 24, 27],
            "output_print_density_alt_rgb": _r(d_print_26, 6),
        }

    # --- Print dye fade ------------------------------------------------------
    pf_cfg = dict(stock_arch["printFade"])
    d_2383 = out["print_2383"]["output_print_density_rgb"]
    d_faded, t_faded = film.apply_print_fade(np.asarray(d_2383), pf_cfg)
    out["print_fade"] = {
        "description": "Differential cyan-first print dye fade: D' = D * (1 - dyeAttenuationCMY) + lift * clip(D/0.6)",
        "printFade_cfg": _r(pf_cfg, 6),
        "input_print_density_rgb": _r(np.asarray(d_2383), 6),
        "output_print_density_rgb": _r(d_faded, 6),
        "output_transmittance_rgb": _r(t_faded, 7),
    }

    # --- Viewing conditions --------------------------------------------------
    view_cfg = dict(stock_500t["viewing"])
    t_patch = _fixture_transmittance_patch()
    viewed = film.apply_viewing(t_patch, view_cfg, width_px=t_patch.shape[1])
    out["viewing"] = {
        "description": "Surround gamma -> projection flare (uniform + blurred veiling) -> black-point tightening",
        "viewing_cfg": _r(view_cfg, 6),
        "width_px": int(t_patch.shape[1]),
        "input_transmittance_rgb": _r(t_patch, 6),
        "output_viewed_rgb": _r(viewed, 7),
    }

    # --- Oklab + Hunt --------------------------------------------------------
    percept_cfg = dict(stock_500t["perceptual"])
    oop = _fixture_oop_colors()
    lab_before = film.linear_to_oklab(oop)
    hunt_out = film.apply_hunt_oklab(oop, percept_cfg, saturation=1.0)
    lab_after = film.linear_to_oklab(np.maximum(hunt_out, 0.0))
    out["hunt_oklab"] = {
        "description": "Oklab Hunt effect: chroma scaled by 1 - k (1 - smoothstep(0, knee, L))",
        "perceptual_cfg": _r(percept_cfg, 6),
        "saturation": 1.0,
        "input_linear_rgb": _r(oop, 6),
        "oklab_before_rgb": _r(lab_before, 7),
        "oklab_after_rgb": _r(lab_after, 7),
        "output_linear_rgb": _r(hunt_out, 6),
    }

    # --- Dye matrix + highlight desat + OETF --------------------------------
    export_cfg = dict(stock_500t["export"])
    dye_in = _fixture_transmittance_patch(8, 12) * 0.85
    dye_out = film.apply_dye_matrix_highlight_desat(dye_in, export_cfg)
    dye_srgb = film.srgb_oetf(dye_out)
    out["dye_export"] = {
        "description": "Dye matrix -> smooth highlight chroma roll-off -> clamp -> sRGB OETF",
        "export_cfg": _r(export_cfg, 6),
        "input_linear_rgb": _r(dye_in, 6),
        "output_linear_rgb": _r(dye_out, 7),
        "output_srgb": _r(dye_srgb, 7),
    }

    # --- Full deterministic stock renders (grain disabled) -------------------
    fixture_img = _fixture_stock_image()
    overrides = {
        "grain_scale": 0.0,
        "neg_exposure_ev": 0.0,
        "printer_lights": [25, 25, 25],
        "scene_illuminant_xy": SCENE_D65_XY,
    }
    stocks_out: dict[str, Any] = {}
    for stock_id in STOCK_IDS:
        profile = film.load_film_stock(stock_id)
        res = film.render_film_v2(fixture_img, profile, overrides=overrides, seed=7, return_trace=True)
        tr = res["trace"]
        stocks_out[stock_id] = {
            "stock_id": stock_id,
            "grain_disabled": True,
            "overrides": {
                "grain_scale": 0.0,
                "neg_exposure_ev": 0.0,
                "printer_lights": [25, 25, 25],
                "scene_illuminant_xy": SCENE_D65_XY,
            },
            "balance_kelvin": float(profile["balanceKelvin"]),
            "cat16_degree_factor": float(profile["cat16DegreeFactor"]),
            "cat16_degree": _r(tr["cat16_degree"], 6),
            "input_linear_rgb": _r(fixture_img, 6),
            "cat16_linear_rgb": _r(tr["cat16"], 6),
            "neutralized_linear_rgb": _r(tr["neutralized"], 6),
            "exposed_linear_rgb": _r(tr["exposed"], 6),
            "halated_linear_rgb": _r(tr["halated"], 6),
            "neg_density_dir_rgb": _r(tr["neg_density_dir"], 6),
            "print_density_rgb": _r(tr["print_density"], 6),
            "viewed_transmittance_rgb": _r(tr["viewed"], 7),
            "linear_out_rgb": _r(tr["linear_out"], 7),
            "output_srgb": _r(tr["display"], 7),
        }
    out["stocks_deterministic"] = stocks_out

    # --- Deterministic grain reference patch ---------------------------------
    grain_density_in = _fixture_grain_density()
    grain_cfg = dict(stock_500t["grain"])
    grain_out = film.apply_grain(grain_density_in, grain_cfg, seed=12345, grain_scale=1.0)
    out["grain_reference"] = {
        "description": "Negative-space clumped Gaussian grain, sigma_c = grainSigma_c * grainScale * sqrt(max(D_c, dMin)), unit-variance clump-normalized noise",
        "grain_cfg": _r(grain_cfg, 6),
        "seed": 12345,
        "grain_scale": 1.0,
        "input_neg_density_rgb": _r(grain_density_in, 6),
        "output_neg_density_rgb": _r(grain_out, 6),
    }

    # --- Film fixture metadata -----------------------------------------------
    out["_fixture_shapes"] = {
        "halation": [int(_fixture_halation_input().shape[0]), int(_fixture_halation_input().shape[1])],
        "stocks": [int(fixture_img.shape[0]), int(fixture_img.shape[1])],
    }
    return out


# ---------------------------------------------------------------------------
# Optical fixtures
# ---------------------------------------------------------------------------


def _radial_profile_3ch(kernel: np.ndarray, bins: int = RADIAL_BINS) -> list[list[float]]:
    """Sum of kernel energy per radial bin in unit-ball radius [0, 1]."""
    arr = np.asarray(kernel, dtype=np.float64)
    size = arr.shape[0]
    center = 0.5 * (size - 1)
    radius_px = 0.5 * size - 1.0
    yy, xx = np.mgrid[0:size, 0:size]
    rr = np.hypot(xx - center, yy - center) / radius_px
    # Clip into the last bin so any sub-pixel spill beyond r = 1 still counts
    # (per-channel bin sums then equal the kernel energy = 1.0).
    idx = np.clip(np.floor(rr * bins).astype(np.int64), 0, bins - 1)
    out = np.zeros((bins, 3), dtype=np.float64)
    for c in range(3):
        out[:, c] = np.bincount(idx.ravel(), weights=arr[..., c].ravel(), minlength=bins)
    return _r(out, 6)


def _axis_profile_3ch(kernel: np.ndarray, direction: float, samples: int = AXIS_SAMPLES) -> list[list[float]]:
    """Kernel values along +u (``direction=+1``) or -u (``direction=-1``) at
    radii 0.1 .. 0.9, averaged over a +/- 2 px tangential strip."""
    arr = np.asarray(kernel, dtype=np.float64)
    size = arr.shape[0]
    center = 0.5 * (size - 1)
    radius_px = 0.5 * size - 1.0
    rows_out: list[list[float]] = []
    for k in range(samples):
        rr = 0.10 + 0.80 * k / (samples - 1)
        row = center - direction * rr * radius_px
        r0 = int(round(row))
        lo, hi = max(r0 - 2, 0), min(r0 + 3, size)
        cols = slice(max(int(center) - 2, 0), min(int(center) + 3, size))
        rows_out.append(arr[lo:hi, cols, :].mean(axis=(0, 1)))
    return _r(rows_out, 8)


def build_optical_fixtures() -> dict[str, Any]:
    """Build Stage 7/8, Huber IRLS and CoC golden fixtures."""
    out: dict[str, Any] = {}

    # --- Stage 8 signed CoC table -------------------------------------------
    coc_tables: dict[str, Any] = {}
    distances = [0.8, 1.5, 3.0, 6.0, 8.0, 50.0]
    for lens_id in psf.LENS_ROSTER:
        prof = psf.load_lens(lens_id)
        row: dict[str, Any] = {
            "width_px": 3000,
            "aperture_physical": None,
            "equivalent_focal_mm": float(prof["equivalentFocalLength35mm"]),
            "equivalent_aperture": float(psf.equivalent_aperture(prof)),
            "z_focus_m": 3.0,
            "distances_m": distances,
            "coc_px": _r([psf.signed_coc_px(z, 3.0, prof, 3000) for z in distances], 6),
            "coc_mm": _r(
                [
                    psf.signed_coc_mm(z, 3.0, float(prof["equivalentFocalLength35mm"]), float(psf.equivalent_aperture(prof)))
                    for z in distances
                ],
                8,
            ),
            "infinity_coc_px": _r([psf.signed_coc_px(math.inf, 3.0, prof, 3000)], 6)[0],
            "manual_focus_1p5m_coc_px_at_8m": _r([psf.signed_coc_px(8.0, 1.5, prof, 3000)], 6)[0],
            "stopped_down_1_stop_coc_px_at_8m": _r(
                [psf.signed_coc_px(8.0, 3.0, prof, 3000, aperture=float(prof["physicalMinAperture"]) * 2.0)],
                6,
            )[0],
        }
        coc_tables[lens_id] = row
    out["signedCoc"] = {
        "description": "CoC_mm = f_eq^2 / (N_eq (z_f - f_eq)) * (z - z_f) / z ; CoC_px = CoC_mm * W_px / 36",
        "lenses": coc_tables,
    }

    # --- 1/40 magnification center bokeh size ratios ------------------------
    out["centerBokeh40x"] = {
        "description": "Stage 8 entrance-pupil center bokeh diameter at 1/40 subject magnification, background at infinity: CoC_mm = (f_eq / N_eq) / 40",
        "magnification": 0.025,
        "ordered_smallest_to_largest": _r(psf.center_bokeh_size_table(1.0 / 40.0), 8),
    }

    # --- Canonical 49x49 PSF radial profiles, axis strips & moments ----------
    psf_rows: dict[str, Any] = {}
    for lens_id in psf.LENS_ROSTER:
        prof = psf.load_lens(lens_id)
        entry: dict[str, Any] = {}
        for key in ("front", "rear"):
            cells: dict[str, Any] = {}
            for h in PSF_FIELDS:
                kernel = psf.bake_psf(prof, key, h, aperture=None, size=49)
                mom = psf.psf_moments(kernel)
                cells[f"{h:.2f}"] = {
                    "field_height": h,
                    "energy_rgb": _r(mom["energy"], 8),
                    "rms_rgb": _r([mom["rms_r"], mom["rms_g"], mom["rms_b"]], 6),
                    "centroid_vu_rgb": _r([mom["centroid_r"], mom["centroid_g"], mom["centroid_b"]], 6),
                    "radial_bins_rgb": _radial_profile_3ch(kernel),
                    "axis_top_u_rgb": _axis_profile_3ch(kernel, +1.0),
                    "axis_bottom_u_rgb": _axis_profile_3ch(kernel, -1.0),
                }
            entry[key] = {"cell_size": 49, "aperture_physical": None, "fields": cells}
        psf_rows[lens_id] = entry
    out["psfCanonical49"] = {
        "description": "Canonical 49x49 normalized RGB PSF kernels at open stop: per-channel energy, moments, 18 radial energy bins (r in [0,1]), and +/-u axis strips at r = 0.10..0.90",
        "radial_bins": RADIAL_BINS,
        "axis_samples": AXIS_SAMPLES,
        "axis_radii": _r(np.linspace(0.10, 0.90, AXIS_SAMPLES), 4),
        "lenses": psf_rows,
    }

    # --- Aperture stop-down diagnostics --------------------------------------
    stop_rows: dict[str, Any] = {}
    for lens_id in psf.LENS_ROSTER:
        prof = psf.load_lens(lens_id)
        n0 = float(prof["physicalMinAperture"])
        entry: dict[str, Any] = {}
        for key in ("front", "rear"):
            d_open = psf.pupil_diagnostics(prof, key, 0.97, aperture=n0)
            d_stop = psf.pupil_diagnostics(prof, key, 0.97, aperture=n0 * 4.0)
            entry[key] = {
                "open": _r({k: d_open[k] for k in ("clip_fraction", "rms_r", "rms_g", "rms_b", "loca_rms_delta", "aperture_factor")}, 6),
                "stopped_4x": _r({k: d_stop[k] for k in ("clip_fraction", "rms_r", "rms_g", "rms_b", "loca_rms_delta", "aperture_factor")}, 6),
            }
        stop_rows[lens_id] = entry
    out["apertureStopDown"] = {
        "description": "Field 0.97 open stop vs 4x physical f-number: clipping removal, LoCA reduction, aperture factor 0.25",
        "lenses": stop_rows,
    }

    # --- Huber IRLS fixture --------------------------------------------------
    x = np.linspace(0.6, 9.0, 100).reshape(10, 10)
    y = 0.72 * x + 0.35
    flat_idx = [3, 17, 24, 31, 38, 45, 52, 59, 66, 73, 80, 86, 91, 95, 97]
    offsets = [4.2, -3.1, 5.6, -2.4, 3.3, -4.8, 2.9, -5.2, 4.7, -2.2, 3.9, -4.1, 2.6, 5.1, -3.6]
    y_flat = y.ravel().copy()
    for idx, off in zip(flat_idx, offsets):
        y_flat[idx] += off
    y_corrupt = y_flat.reshape(10, 10)
    huber = opt.huber_irls_affine(x, y_corrupt, delta=0.05)
    out["huberIrls"] = {
        "description": "Huber IRLS affine d_aligned = a * d_tile + b, delta = 0.05 m, 15% corrupted outliers (fixed indices/offsets)",
        "delta": 0.05,
        "tile_shape": [10, 10],
        "d_tile": _r(x, 6),
        "d_global_corrupt": _r(y_corrupt, 6),
        "outlier_flat_indices": flat_idx,
        "outlier_offsets": offsets,
        "expected_a": _r(huber["a"], 8),
        "expected_b": _r(huber["b"], 8),
        "expected_r2": _r(huber["r2"], 6),
        "expected_inlier_rmse": _r(huber["inlier_rmse"], 6),
        "expected_valid": bool(huber["valid"]),
    }

    # --- CoC formula spot check ----------------------------------------------
    coc_mm = psf.signed_coc_mm(8.0, 3.0, 93.0, 2.0)
    out["cocFormula"] = {
        "description": "Single-point Stage 8 CoC spot check",
        "equivalent_focal_mm": 93.0,
        "equivalent_aperture": 2.0,
        "z_focus_m": 3.0,
        "z_m": 8.0,
        "width_px": 3000,
        "coc_mm": _r(coc_mm, 8),
        "coc_px": _r(coc_mm * 3000.0 / 36.0, 6),
    }
    return out


def build_golden_vectors() -> dict[str, Any]:
    """Build the full golden vector dictionary (rounded, JSON-safe)."""
    meta = {
        "name": "cineglass_golden_parity",
        "version": GOLDEN_VERSION,
        "generatedBy": "Tests/PythonReference/export_golden_vectors.py",
        "targets": [
            "Stage 4 FilmV2ColorMathTests (PSNR > 45 dB vs Python reference; grain disabled fixtures are exact)",
            "Stage 5 CoCAndPSFTests (per-channel PSF energy 1.0 +/- 1e-4; canonical 49x49 radial profiles)",
            "Stage 5 DepthTilingMathTests (Huber IRLS affine fixture)",
        ],
        "floatPolicy": "Values rounded to 6-8 decimal places; treat as fp32 reference (tolerance ~1e-4)",
        "lensRoster": list(psf.LENS_ROSTER),
        "fieldHeights": list(psf.FIELD_HEIGHTS),
        "wavelengthsNm": dict(psf.WAVELENGTHS_NM),
        "signs": {"front": -1, "rear": 1},
        "atlas": {"cols": 13, "rows": 8, "cellSize": 49, "format": "RGBA16Float"},
    }
    return {
        "meta": meta,
        "filmV2": build_film_fixtures(),
        "optical": build_optical_fixtures(),
    }


def _is_number(v: Any) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def _dumps_compact(obj: Any, level: int = 0, out: list[str] | None = None) -> str:
    """Pretty JSON that keeps numeric arrays on single lines (compact + readable)."""
    if out is None:
        out = []
        _dumps_compact(obj, 0, out)
        return "".join(out)
    pad = " " * level
    if isinstance(obj, dict):
        if not obj:
            out.append("{}")
            return "".join(out)
        out.append("{\n")
        items = list(obj.items())
        for i, (key, value) in enumerate(items):
            out.append(" " * (level + 1) + json.dumps(str(key)) + ": ")
            _dumps_compact(value, level + 1, out)
            out.append(",\n" if i < len(items) - 1 else "\n")
        out.append(pad + "}")
    elif isinstance(obj, list):
        if not obj:
            out.append("[]")
        elif all(_is_number(v) for v in obj):
            out.append(json.dumps(obj, separators=(",", ":"), allow_nan=False))
        elif all(isinstance(v, list) and all(_is_number(x) for x in v) for v in obj):
            out.append("[\n")
            for i, row in enumerate(obj):
                out.append(" " * (level + 1) + json.dumps(row, separators=(",", ":"), allow_nan=False))
                out.append(",\n" if i < len(obj) - 1 else "\n")
            out.append(pad + "]")
        else:
            out.append("[\n")
            for i, value in enumerate(obj):
                out.append(" " * (level + 1))
                _dumps_compact(value, level + 1, out)
                out.append(",\n" if i < len(obj) - 1 else "\n")
            out.append(pad + "]")
    else:
        out.append(json.dumps(obj, allow_nan=False))
    return "".join(out)


def export_golden_vectors(path: str | Path | None = None) -> Path:
    """Write ``golden_parity_v1.json`` and return its path."""
    out_path = Path(path) if path else GOLDEN_PATH
    out_path.parent.mkdir(parents=True, exist_ok=True)
    vectors = build_golden_vectors()
    text = _dumps_compact(vectors) + "\n"
    with out_path.open("w", encoding="utf-8", newline="\n") as handle:
        handle.write(text)
    return out_path


def load_golden_vectors(path: str | Path | None = None) -> dict[str, Any]:
    in_path = Path(path) if path else GOLDEN_PATH
    with in_path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Export CineGlass golden parity vectors.")
    parser.add_argument("--out", default=None, help="Output JSON path (default: Tests/PythonReference/golden_vectors/golden_parity_v1.json)")
    args = parser.parse_args(argv)
    path = export_golden_vectors(args.out)
    size_kb = path.stat().st_size / 1024.0
    print(f"Wrote {path} ({size_kb:.1f} KB)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
