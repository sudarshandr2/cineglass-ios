"""CineGlass Film V2 physical motion-picture film reference engine (Stage 3).

Implements the 15-step photochemical pipeline from ``PLAN.md`` Section 5 in
NumPy float64 (golden math), reading every stock parameter from
``Resources/FilmStocks/*.json`` (the single source of truth shared with the
Stage 4 Swift/Metal engine):

  1. Linear sRGB input (+ inverse sRGB EOTF helper for non-RAW imports)
  2. Light Analysis: EV100, adapting luminance L_A, log-average key,
     backlight / high-key / specular fractions, 7-class luminance zone weights,
     scene illuminant chromaticity
  3. Lab Timing: auto negative exposure offset from the 7-class key, auto or
     manual R/G/B printer lights (0..50, neutral 25/25/25), print contrast and
     saturation
  4. CAT16 chromatic adaptation (incomplete adaptation degree D) + sensor
     highlight clip neutralization
  5. Virtual Exposure (E * 2^dEV) + smooth rational sensor clip extension
  6. Scene-linear, frame-ratio scaled red/orange Halation
  7. Negative H&D characteristic curves (per-layer logistic, midtone gamma 0.60)
  8. DIR couplers (edge adjacency enhancement + density-dependent 3x3
     interlayer matrix)
  9. Physical film grain in negative density space (sigma ~ sqrt(D), clumped)
 10. Negative Stage Fade (optional)
 11. Kodak 2383 / Fuji 3513 print stage (printer lights + calibrated print
     curves -> transmittance T = 10^-D)
 12. Print Dye Fade (optional, differential cyan-first)
 13. Viewing conditions (surround gamma, optical projection flare, black tighten)
 14. Perceptual model: Hunt effect in Oklab (dark-luminance chroma attenuation)
 15. Dye matrix + smooth highlight desaturation + sRGB display encode

All formulas are deterministic and use only operations trivially portable to
Metal Shading Language (logistic/exp, gaussian blur, 3x3 matmuls, cube roots,
power curves). GPU kernels run in fp32; this reference accumulates in fp64 and
exports fp32-rounded golden vectors.
"""

from __future__ import annotations

import argparse
import json
import math
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

import numpy as np
from scipy.ndimage import gaussian_filter

# ---------------------------------------------------------------------------
# Paths & shared constants
# ---------------------------------------------------------------------------

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[1]
FILM_STOCKS_DIR = REPO_ROOT / "Resources" / "FilmStocks"
CHART_DIR = REPO_ROOT / "build" / "stage3_charts"

MID_GRAY = 0.18
LUMA_REC709 = np.array([0.2126, 0.7152, 0.0722], dtype=np.float64)
LUMINANCE_SCALE_CD = 100.0  # linear 1.0 maps to 100 cd/m^2 scene luminance

# Linear sRGB (D65) <-> CIE XYZ (IEC 61966-2-1, Lindbloom)
SRGB_TO_XYZ_D65 = np.array(
    [
        [0.4124564, 0.3575761, 0.1804375],
        [0.2126729, 0.7151522, 0.0721750],
        [0.0193339, 0.1191920, 0.9503041],
    ],
    dtype=np.float64,
)
XYZ_TO_SRGB_D65 = np.array(
    [
        [3.2404542, -1.5371385, -0.4985314],
        [-0.9692660, 1.8760108, 0.0415560],
        [0.0556434, -0.2040259, 1.0572252],
    ],
    dtype=np.float64,
)

# CAT16 cone response matrix (Li et al. 2017, CIE 2016 colour appearance)
CAT16_MATRIX = np.array(
    [
        [0.401288, 0.650173, -0.051461],
        [-0.250268, 1.204414, 0.045854],
        [-0.002079, 0.048952, 0.953127],
    ],
    dtype=np.float64,
)
CAT16_INVERSE = np.array(
    [
        [1.86206786, -1.01125463, 0.14918677],
        [0.38752654, 0.62144744, -0.00897398],
        [-0.01584150, -0.03412294, 1.04996444],
    ],
    dtype=np.float64,
)

# Oklab (Bjorn Ottosson, 2020)
OKLAB_M1 = np.array(
    [
        [0.4122214708, 0.5363325363, 0.0514459929],
        [0.2119034982, 0.6806995451, 0.1073969566],
        [0.0883024619, 0.2817188376, 0.6299787005],
    ],
    dtype=np.float64,
)
OKLAB_M2 = np.array(
    [
        [0.2104542553, 0.7936177850, -0.0040720468],
        [1.9779984951, -2.4285922050, 0.4505937099],
        [0.0259040371, 0.7827717662, -0.8086757660],
    ],
    dtype=np.float64,
)
OKLAB_M2_INV = np.linalg.inv(OKLAB_M2)
OKLAB_M1_INV = np.linalg.inv(OKLAB_M1)

# 7 luminance zones in stops relative to mid-gray (zone 0 = deep shadow ... 6 = specular)
DEFAULT_ZONE_BOUNDARIES = [-4.0, -2.0, -0.7, 0.7, 2.2, 4.0]
DEFAULT_ZONE_CENTERS = [-5.0, -3.0, -1.35, 0.0, 1.45, 3.1, 5.0]
PRINTER_LIGHT_MIN = 0
PRINTER_LIGHT_MAX = 50
PRINTER_LIGHT_NEUTRAL = 25

PRINT_STOCK_LIBRARY_FILES = {
    "kodak2383": "vision3_500t_2383",
    "fuji3513": "vision3_500t_3513",
}

_CHART_FONT_CANDIDATES = (
    "C:/Windows/Fonts/segoeui.ttf",
    "C:/Windows/Fonts/consola.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
)
_CHART_FONT_BOLD_CANDIDATES = (
    "C:/Windows/Fonts/segoeuib.ttf",
    "C:/Windows/Fonts/seguisb.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
)
_CHART_MONO_CANDIDATES = (
    "C:/Windows/Fonts/consola.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
)


# ---------------------------------------------------------------------------
# Small numeric helpers
# ---------------------------------------------------------------------------


def _as_rgb_array(rgb: np.ndarray) -> np.ndarray:
    arr = np.asarray(rgb, dtype=np.float64)
    if arr.shape[-1] != 3:
        raise ValueError(f"expected RGB array with trailing axis 3, got {arr.shape}")
    return arr


def _smoothstep(edge0: float, edge1: float, x: np.ndarray | float) -> np.ndarray | float:
    if edge1 <= edge0:
        return np.where(np.asarray(x) >= edge0, 1.0, 0.0)
    t = np.clip((np.asarray(x, dtype=np.float64) - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _luma(rgb: np.ndarray) -> np.ndarray:
    return rgb @ LUMA_REC709


def _gaussian_blur_2d(field: np.ndarray, sigma: float) -> np.ndarray:
    sigma = float(max(sigma, 1e-4))
    if field.ndim == 2:
        return gaussian_filter(field, sigma=sigma, mode="nearest")
    out = np.empty_like(field)
    for c in range(field.shape[-1]):
        out[..., c] = gaussian_filter(field[..., c], sigma=sigma, mode="nearest")
    return out


# ---------------------------------------------------------------------------
# Stock loading
# ---------------------------------------------------------------------------


def list_film_stocks() -> list[str]:
    """Canonical film stock ids in roster order (PLAN.md Section 6.2)."""
    return sorted(p.stem for p in FILM_STOCKS_DIR.glob("*.json"))


def load_film_stock(stock: str | Path | Mapping[str, Any]) -> dict[str, Any]:
    """Load a film stock JSON profile (by id, path, or pass-through mapping)."""
    if isinstance(stock, Mapping):
        profile = dict(stock)
    else:
        path = Path(stock)
        if not path.exists():
            path = FILM_STOCKS_DIR / f"{stock}.json"
        with path.open("r", encoding="utf-8") as handle:
            profile = json.load(handle)
    required = (
        "id",
        "displayName",
        "shortBadge",
        "balanceKelvin",
        "cat16DegreeFactor",
        "sensor",
        "halation",
        "negativeCurve",
        "dirCoupler",
        "grain",
        "negativeFade",
        "printStock",
        "printFade",
        "viewing",
        "perceptual",
        "export",
        "timing",
    )
    missing = [key for key in required if key not in profile]
    if missing:
        raise ValueError(f"film stock profile missing keys: {missing}")
    return profile


def load_print_stock(family: str) -> dict[str, Any]:
    """Return the embedded printStock block for ``kodak2383`` or ``fuji3513``."""
    family_key = family.lower()
    if family_key not in PRINT_STOCK_LIBRARY_FILES:
        raise ValueError(f"unknown print stock family: {family}")
    profile = load_film_stock(PRINT_STOCK_LIBRARY_FILES[family_key])
    stock = dict(profile["printStock"])
    if stock["family"].lower() != family_key:
        raise ValueError(f"library file printStock mismatch for {family}")
    return stock


# ---------------------------------------------------------------------------
# Step 1: transfer functions & color space conversions
# ---------------------------------------------------------------------------


def srgb_eotf(encoded: np.ndarray) -> np.ndarray:
    """Inverse sRGB EOTF: display-encoded [0,1] -> linear light."""
    e = np.asarray(encoded, dtype=np.float64)
    e = np.clip(e, 0.0, 1.0)
    return np.where(e <= 0.04045, e / 12.92, ((e + 0.055) / 1.055) ** 2.4)


def srgb_oetf(linear: np.ndarray) -> np.ndarray:
    """sRGB OETF: linear light -> display-encoded [0,1]."""
    x = np.clip(np.asarray(linear, dtype=np.float64), 0.0, 1.0)
    return np.where(x <= 0.0031308, 12.92 * x, 1.055 * np.power(x, 1.0 / 2.4) - 0.055)


def linear_srgb_to_xyz(rgb: np.ndarray) -> np.ndarray:
    return _as_rgb_array(rgb) @ SRGB_TO_XYZ_D65.T


def xyz_to_linear_srgb(xyz: np.ndarray) -> np.ndarray:
    return _as_rgb_array(xyz) @ XYZ_TO_SRGB_D65.T


# ---------------------------------------------------------------------------
# CCT / white points (Planckian locus approximation, Kang et al. 2002)
# ---------------------------------------------------------------------------


def cct_to_xy(kelvin: float) -> tuple[float, float]:
    """Approximate Planckian locus chromaticity for 1667 K .. 25000 K."""
    t = float(np.clip(kelvin, 1667.0, 25000.0))
    if t <= 4000.0:
        x = (
            -0.2661239e9 / t**3
            - 0.2343589e6 / t**2
            + 0.8776956e3 / t
            + 0.179910
        )
    else:
        x = (
            -3.0258469e9 / t**3
            + 2.1070379e6 / t**2
            + 0.2226347e3 / t
            + 0.240390
        )
    if t <= 2222.0:
        y = -1.1063814 * x**3 - 1.34811020 * x**2 + 2.18555832 * x - 0.20219683
    elif t <= 4000.0:
        y = -0.9549476 * x**3 - 1.37418593 * x**2 + 2.09137015 * x - 0.16748867
    else:
        y = 3.0817580 * x**3 - 5.87338670 * x**2 + 3.75112997 * x - 0.37001483
    return float(x), float(y)


def xy_to_xyz(xy: Sequence[float], luminance: float = 1.0) -> np.ndarray:
    x, y = float(xy[0]), float(xy[1])
    y = max(y, 1e-6)
    return np.array([x / y, 1.0, (1.0 - x - y) / y], dtype=np.float64) * float(luminance)


def estimate_cct_from_xy(xy: Sequence[float]) -> float:
    """McCamy approximation (deterministic, used for telemetry only)."""
    x, y = float(xy[0]), float(xy[1])
    denom = 0.1858 - y
    if abs(denom) < 1e-4:
        denom = 1e-4 if denom >= 0.0 else -1e-4
    n = (x - 0.3320) / denom
    cct = 449.0 * n**3 + 3525.0 * n**2 + 6823.3 * n + 5520.33
    return float(np.clip(cct, 1500.0, 25000.0))


# ---------------------------------------------------------------------------
# Step 4a: CAT16 chromatic adaptation
# ---------------------------------------------------------------------------


def adaptation_degree(degree_factor: float, adapting_luminance: float) -> float:
    """Incomplete adaptation degree D in [0, 1].

    CIE 2004 luminance-dependent degree ``D_cie = 1 - exp(-(L_A + 42) / 92) / 3.6``
    scaled by the stock's ``cat16DegreeFactor`` so stock profiles can tune how
    strongly tungsten vs daylight balance casts are rendered.
    """
    la = max(float(adapting_luminance), 0.0)
    d_cie = 1.0 - math.exp(-(la + 42.0) / 92.0) / 3.6
    return float(np.clip(degree_factor * d_cie, 0.0, 1.0))


def cat16_matrix(
    scene_xy: Sequence[float],
    balance_kelvin: float,
    degree_factor: float,
    adapting_luminance: float,
) -> tuple[np.ndarray, float]:
    """Return the 3x3 linear-sRGB adaptation matrix and the degree D used."""
    degree = adaptation_degree(degree_factor, adapting_luminance)
    src_xyz = xy_to_xyz(scene_xy, 1.0)
    dst_xyz = xy_to_xyz(cct_to_xy(balance_kelvin), 1.0)
    src_cone = CAT16_MATRIX @ src_xyz
    dst_cone = CAT16_MATRIX @ dst_xyz
    gains = degree * (dst_cone / np.maximum(src_cone, 1e-9)) + (1.0 - degree)
    m_xyz = CAT16_INVERSE @ np.diag(gains) @ CAT16_MATRIX
    m_rgb = XYZ_TO_SRGB_D65 @ m_xyz @ SRGB_TO_XYZ_D65
    return m_rgb, degree


def apply_cat16(
    rgb: np.ndarray,
    scene_xy: Sequence[float],
    balance_kelvin: float,
    degree_factor: float,
    adapting_luminance: float,
) -> np.ndarray:
    """Adapt linear sRGB from the scene illuminant white to the film balance white."""
    arr = _as_rgb_array(rgb)
    matrix, _ = cat16_matrix(scene_xy, balance_kelvin, degree_factor, adapting_luminance)
    return arr @ matrix.T


# ---------------------------------------------------------------------------
# Step 4b / 5: sensor clip neutralization, virtual exposure, clip extension
# ---------------------------------------------------------------------------


def neutralize_sensor_clip(
    rgb: np.ndarray, clip_level: float = 1.0, strength: float = 0.55
) -> np.ndarray:
    """Partially neutralize channels clipped above the sensor white level.

    For pixels whose maximum channel exceeds ``clip_level``, the lower channels
    are lifted toward a neutral (max, max, max) by ``strength * smooth amount``
    (linear ramp over one stop of overexposure), preventing magenta/cyan clipped
    highlight fringes before the film curve.
    """
    arr = _as_rgb_array(rgb)
    m = np.max(arr, axis=-1, keepdims=True)
    excess = np.maximum(m - clip_level, 0.0)
    amount = np.clip(excess / max(clip_level, 1e-6), 0.0, 1.0) * float(strength)
    return arr + (m - arr) * amount


def extend_sensor_clip(
    rgb: np.ndarray, clip_level: float = 1.0, headroom: float = 16.0
) -> np.ndarray:
    """Smooth rational highlight shoulder extension above the sensor clip.

    ``f(x) = c`` for x <= c; ``f(x) = c + L (x - c) / (L + (x - c))`` above c.
    C1-continuous at the clip, monotonic, asymptote ``c + L``.
    """
    arr = _as_rgb_array(rgb)
    c = float(clip_level)
    big_l = float(max(headroom, 1e-6))
    x = np.maximum(arr, 0.0)
    over = np.maximum(x - c, 0.0)
    return np.where(x > c, c + big_l * over / (big_l + over), x)


def apply_virtual_exposure(
    rgb: np.ndarray,
    delta_ev: float,
    clip_level: float = 1.0,
    headroom: float = 16.0,
) -> np.ndarray:
    """Linear re-exposure ``E * 2^dEV`` followed by clip-extension shoulder."""
    arr = _as_rgb_array(rgb)
    exposed = np.maximum(arr, 0.0) * (2.0 ** float(delta_ev))
    return extend_sensor_clip(exposed, clip_level=clip_level, headroom=headroom)


# ---------------------------------------------------------------------------
# Step 6: Halation (scene-linear, frame-ratio scaled radial PSF)
# ---------------------------------------------------------------------------


def make_halation_psf_sigmas(radius_fraction: float, width_px: int | float) -> tuple[float, float]:
    """Resolution-independent halation kernel: a wide halo plus a tight core."""
    sigma = max(float(radius_fraction) * float(width_px), 0.35)
    return sigma, sigma * 0.35


def apply_halation(
    rgb: np.ndarray, halation_cfg: Mapping[str, Any], width_px: int | float
) -> np.ndarray:
    """Add red/orange anti-halation scatter around scene-linear highlights.

    Highlight excess ``max(E - threshold, 0)`` is converted to luminance,
    convolved with a 70/30 wide/core Gaussian pair whose sigmas scale with the
    frame width, and added back tinted by ``tintRGB`` scaled by ``strength``.
    """
    arr = np.maximum(_as_rgb_array(rgb), 0.0)
    threshold = float(halation_cfg["threshold"])
    strength = float(halation_cfg["strength"])
    tint = np.asarray(halation_cfg["tintRGB"], dtype=np.float64)
    if strength <= 0.0:
        return arr
    excess_luma = np.maximum(arr - threshold, 0.0) @ LUMA_REC709
    sigma_wide, sigma_core = make_halation_psf_sigmas(
        float(halation_cfg["radiusFraction"]), width_px
    )
    halo = 0.70 * _gaussian_blur_2d(excess_luma, sigma_wide) + 0.30 * _gaussian_blur_2d(
        excess_luma, sigma_core
    )
    return arr + (strength * halo)[..., None] * tint[None, None, :]


# ---------------------------------------------------------------------------
# Step 7: Negative H&D characteristic curves
# ---------------------------------------------------------------------------


def negative_curve_params(neg_cfg: Mapping[str, Any]) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Return (gamma, d_min, d_max, logE_ref) per RGB channel."""
    gamma = np.asarray(neg_cfg["gammaRGB"], dtype=np.float64)
    d_min = np.asarray(neg_cfg["dMinRGB"], dtype=np.float64)
    d_max = np.asarray(neg_cfg["dMaxRGB"], dtype=np.float64)
    speeds = np.asarray(neg_cfg.get("layerSpeedLogE", [0.0, 0.0, 0.0]), dtype=np.float64)
    log_e_ref = math.log10(MID_GRAY) + speeds
    return gamma, d_min, d_max, log_e_ref


def negative_logistic_slope(
    log_e: np.ndarray, gamma: float, d_min: float, d_max: float, log_e_ref: float
) -> np.ndarray:
    """dD/d(log10 H) of the negative logistic curve."""
    delta_d = max(d_max - d_min, 1e-9)
    k = 4.0 * float(gamma) / delta_d
    x = np.asarray(log_e, dtype=np.float64) - log_e_ref
    y = 1.0 / (1.0 + np.exp(-k * x))
    return delta_d * k * y * (1.0 - y)


def negative_hd_density(
    log_e: np.ndarray, gamma: float, d_min: float, d_max: float, log_e_ref: float
) -> np.ndarray:
    """Logistic H&D curve: D = dMin + (dMax - dMin) * sigmoid(k (logH - logH_ref)).

    ``k = 4 * gamma / (dMax - dMin)`` so the midtone slope at ``logH_ref`` is
    exactly ``gamma`` (PLAN: ~0.60), with long toe and shoulder latitude.
    """
    delta_d = max(d_max - d_min, 1e-9)
    k = 4.0 * float(gamma) / delta_d
    x = np.asarray(log_e, dtype=np.float64) - log_e_ref
    z = np.clip(-k * x, -60.0, 60.0)
    y = 1.0 / (1.0 + np.exp(z))
    return d_min + delta_d * y


def negative_curve(exposure_rgb: np.ndarray, neg_cfg: Mapping[str, Any]) -> np.ndarray:
    """Map linear exposure E to negative density D (per channel)."""
    arr = np.maximum(_as_rgb_array(exposure_rgb), 0.0)
    log_e = np.log10(np.maximum(arr, 1e-8))
    gamma, d_min, d_max, log_e_ref = negative_curve_params(neg_cfg)
    out = np.empty_like(arr)
    for c in range(3):
        out[..., c] = negative_hd_density(log_e[..., c], gamma[c], d_min[c], d_max[c], log_e_ref[c])
    return out


# ---------------------------------------------------------------------------
# Step 8: DIR couplers
# ---------------------------------------------------------------------------


def dir_identity_matrix() -> np.ndarray:
    return np.array(
        [
            [0.0, -0.05, 0.02],
            [0.05, 0.0, -0.03],
            [-0.02, 0.04, 0.0],
        ],
        dtype=np.float64,
    )


def apply_dir_couplers(
    density: np.ndarray,
    dir_cfg: Mapping[str, Any],
    neg_cfg: Mapping[str, Any],
    pixel_scale: float = 1.0,
) -> np.ndarray:
    """Edge adjacency enhancement + density-dependent 3x3 interlayer coupling.

    1. Edge adjacency: ``D += edgeStrength * (D - G_sigma(D))`` (inhibitor
       release sharpens density transitions).
    2. Interlayer: ``D' = (I + densityModulation * t * M_inter) @ D`` where
       ``t = clip((Y_D - dMin_G) / (dMax_G - dMin_G), 0, 1)`` is the normalized
       local mean density, so color bleed between emulsion layers grows with
       density.
    """
    arr = np.asarray(density, dtype=np.float64)
    edge_strength = float(dir_cfg.get("edgeStrength", 0.0))
    edge_sigma = max(float(dir_cfg.get("edgeSigmaPx", 1.0)) * pixel_scale, 1e-3)
    if edge_strength != 0.0:
        blurred = _gaussian_blur_2d(arr, edge_sigma)
        arr = arr + edge_strength * (arr - blurred)
    m_inter = np.asarray(dir_cfg["interlayerMatrix3x3"], dtype=np.float64)
    modulation = float(dir_cfg.get("densityModulation", 0.0))
    if modulation != 0.0 and np.any(m_inter != 0.0):
        _, d_min, d_max, _ = negative_curve_params(neg_cfg)
        mean_d = arr.mean(axis=-1, keepdims=True)
        t = np.clip(
            (mean_d - d_min.mean()) / max(float((d_max - d_min).mean()), 1e-9), 0.0, 1.0
        )
        coupled = arr @ m_inter.T
        arr = arr + modulation * t * coupled
    return np.clip(arr, 0.02, 4.0)


# ---------------------------------------------------------------------------
# Step 9: Physical film grain (negative density space)
# ---------------------------------------------------------------------------


def apply_grain(
    density: np.ndarray,
    grain_cfg: Mapping[str, Any],
    seed: int = 0,
    grain_scale: float = 1.0,
    pixel_scale: float = 1.0,
) -> np.ndarray:
    """Inject spatially clumped noise in negative density space.

    Each channel gets an independent unit-variance Gaussian field, blurred by a
    Gaussian PSF of ``clumpSigmaPx`` (renormalized back to unit variance), then
    multiplied by ``grainSigmaRGB[c] * grain_scale * sqrt(max(D_c, dMin))``.
    """
    arr = np.asarray(density, dtype=np.float64)
    if grain_scale <= 0.0:
        return arr.copy()
    sigma_rgb = np.asarray(grain_cfg["sigmaRGB"], dtype=np.float64)
    clump_sigma = max(float(grain_cfg.get("clumpSigmaPx", 0.8)) * pixel_scale, 1e-3)
    d_floor = float(grain_cfg.get("dMin", 0.02))
    rng = np.random.default_rng(int(seed) & 0xFFFFFFFF)
    out = arr.copy()
    for c in range(3):
        noise = rng.standard_normal(arr.shape[:2])
        if clump_sigma > 0.05:
            noise = gaussian_filter(noise, sigma=clump_sigma, mode="reflect")
        std = float(noise.std())
        if std > 1e-9:
            noise = noise / std
        amp = sigma_rgb[c] * float(grain_scale) * np.sqrt(np.maximum(arr[..., c], d_floor))
        out[..., c] = arr[..., c] + amp * noise
    return out


# ---------------------------------------------------------------------------
# Step 10: Negative stage fade
# ---------------------------------------------------------------------------


def apply_negative_fade(density: np.ndarray, fade_cfg: Mapping[str, Any]) -> np.ndarray:
    """Aged negative base+fog lift and highlight shoulder softening."""
    arr = np.asarray(density, dtype=np.float64)
    if not bool(fade_cfg.get("enabled", False)):
        return arr.copy()
    fog_lift = np.asarray(fade_cfg.get("baseFogLiftRGB", [0.0, 0.0, 0.0]), dtype=np.float64)
    shoulder = float(fade_cfg.get("shoulderSoften", 0.0))
    knee = float(fade_cfg.get("shoulderKnee", 1.45))
    out = arr + fog_lift[None, None, :]
    if shoulder > 0.0:
        over = np.maximum(out - knee, 0.0)
        out = np.where(out > knee, knee + over / (1.0 + shoulder * over), out)
    return np.clip(out, 0.0, 4.0)


# ---------------------------------------------------------------------------
# Step 11: Print stage (Kodak 2383 / Fuji 3513)
# ---------------------------------------------------------------------------


def print_stock_params(print_cfg: Mapping[str, Any]) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    gamma = np.asarray(print_cfg["gammaRGB"], dtype=np.float64)
    d_min = np.asarray(print_cfg["dMinRGB"], dtype=np.float64)
    d_max = np.asarray(print_cfg["dMaxRGB"], dtype=np.float64)
    mid = np.asarray(print_cfg["midDensityRGB"], dtype=np.float64)
    return gamma, d_min, d_max, mid


def print_density(
    neg_density: np.ndarray,
    print_cfg: Mapping[str, Any],
    printer_lights: Sequence[float] = (25, 25, 25),
    contrast: float = 1.0,
) -> np.ndarray:
    """Evaluate the positive-working print curve -> print density D_print.

    ``u_c = D_neg,c - midDensity_c - (L_c - 25) * printerLightStepLogE``
    ``D_print,c = dMin_c + (dMax_c - dMin_c) * sigmoid(k_c * u_c)``
    with ``k_c = 4 * gamma_c * contrast / (dMax_c - dMin_c)``.

    More printer light -> more print exposure -> denser (darker) print. Higher
    negative density -> less light -> thinner print density -> brighter screen.
    """
    arr = _as_rgb_array(neg_density)
    gamma, d_min, d_max, mid = print_stock_params(print_cfg)
    step = float(print_cfg.get("printerLightStepLogE", 0.035))
    lights = np.asarray(printer_lights, dtype=np.float64)
    if lights.shape != (3,):
        raise ValueError("printer_lights must have 3 channels (R, G, B)")
    u = arr - mid[None, None, :] - (lights[None, None, :] - PRINTER_LIGHT_NEUTRAL) * step
    delta_d = np.maximum(d_max - d_min, 1e-9)
    k = 4.0 * gamma * float(contrast) / delta_d
    # Positive u (denser negative -> more light to print) thins print density.
    z = np.clip(k[None, None, :] * u, -60.0, 60.0)
    sig = 1.0 / (1.0 + np.exp(z))
    return d_min[None, None, :] + delta_d[None, None, :] * sig


def print_transmittance(d_print: np.ndarray) -> np.ndarray:
    """Print dye transmittance T = 10^-D_print."""
    return np.power(10.0, -np.asarray(d_print, dtype=np.float64))


# ---------------------------------------------------------------------------
# Step 12: Print dye fade (differential cyan-first)
# ---------------------------------------------------------------------------


def apply_print_fade(
    d_print: np.ndarray, fade_cfg: Mapping[str, Any]
) -> tuple[np.ndarray, np.ndarray]:
    """Attenuate print dye densities and return (faded D_print, transmittance).

    ``dyeAttenuationCMY = [a_C, a_M, a_Y]`` maps to print density channels
    [R (cyan dye), G (magenta dye), B (yellow dye)]: ``D' = D * (1 - a)`` with
    an optional small ``densityLiftRGB`` stain. Cyan fading first leaves a
    warm/reddish cast, especially in highlights.
    """
    arr = np.asarray(d_print, dtype=np.float64)
    if not bool(fade_cfg.get("enabled", False)):
        return arr.copy(), print_transmittance(arr)
    atten = np.asarray(fade_cfg.get("dyeAttenuationCMY", [0.0, 0.0, 0.0]), dtype=np.float64)
    lift = np.asarray(fade_cfg.get("densityLiftRGB", [0.0, 0.0, 0.0]), dtype=np.float64)
    faded = arr * (1.0 - atten[None, None, :]) + lift[None, None, :] * np.clip(arr / 0.6, 0.0, 1.0)
    faded = np.maximum(faded, 0.0)
    return faded, print_transmittance(faded)


# ---------------------------------------------------------------------------
# Step 13: Viewing conditions
# ---------------------------------------------------------------------------


def apply_viewing(
    transmittance: np.ndarray,
    viewing_cfg: Mapping[str, Any],
    width_px: int | float,
) -> np.ndarray:
    """Surround gamma, optical projection flare, and black-point tightening.

    1. ``T = T ^ surroundGamma`` (dim-surround contrast compensation)
    2. ``T = (1 - f) * T + f * (0.6 * mean(T) + 0.4 * blur(T, sigma))`` with
       ``sigma = flareBlurFraction * width_px`` (projection veiling flare)
    3. ``T = clip((T - blackTighten) / (1 - blackTighten), 0, ...)``
    """
    arr = np.maximum(np.asarray(transmittance, dtype=np.float64), 0.0)
    gamma = float(viewing_cfg.get("surroundGamma", 1.0))
    if gamma != 1.0:
        arr = np.power(arr, gamma)
    flare = float(viewing_cfg.get("flareStrength", 0.0))
    if flare > 0.0:
        blur_sigma = max(float(viewing_cfg.get("flareBlurFraction", 0.02)) * float(width_px), 0.5)
        veil = 0.6 * arr.mean(axis=(0, 1), keepdims=True) + 0.4 * _gaussian_blur_2d(arr, blur_sigma)
        arr = (1.0 - flare) * arr + flare * veil
    tighten = float(viewing_cfg.get("blackTighten", 0.0))
    if tighten > 0.0:
        arr = np.maximum(arr - tighten, 0.0) / (1.0 - tighten)
    else:
        arr = np.maximum(arr, 0.0)
    return arr


# ---------------------------------------------------------------------------
# Step 14: Perceptual model - Hunt effect in Oklab
# ---------------------------------------------------------------------------


def linear_to_oklab(rgb: np.ndarray) -> np.ndarray:
    arr = np.maximum(_as_rgb_array(rgb), 0.0)
    lms = arr @ OKLAB_M1.T
    lms_cbrt = np.cbrt(lms)
    return lms_cbrt @ OKLAB_M2.T


def oklab_to_linear(lab: np.ndarray) -> np.ndarray:
    lab_arr = np.asarray(lab, dtype=np.float64)
    lms_cbrt = lab_arr @ OKLAB_M2_INV.T
    lms = lms_cbrt**3
    return lms @ OKLAB_M1_INV.T


def hunt_attenuation(L: np.ndarray, perceptual_cfg: Mapping[str, Any]) -> np.ndarray:
    """Chroma scale factor in [1-k, 1]: 1 for L >= huntLumaKnee, 1-k at L=0."""
    strength = float(perceptual_cfg.get("huntDarkDesatStrength", 0.0))
    knee = max(float(perceptual_cfg.get("huntLumaKnee", 0.3)), 1e-4)
    t = np.clip(np.asarray(L, dtype=np.float64) / knee, 0.0, 1.0)
    ease = t * t * (3.0 - 2.0 * t)
    return 1.0 - strength * (1.0 - ease)


def apply_hunt_oklab(
    rgb_linear: np.ndarray,
    perceptual_cfg: Mapping[str, Any],
    saturation: float = 1.0,
) -> np.ndarray:
    """Attenuate dark-luminance chroma in Oklab while leaving bright chroma intact."""
    lab = linear_to_oklab(rgb_linear)
    atten = hunt_attenuation(lab[..., 0], perceptual_cfg) * float(saturation)
    lab[..., 1] *= atten
    lab[..., 2] *= atten
    return oklab_to_linear(lab)


# ---------------------------------------------------------------------------
# Step 15: Dye matrix, highlight desaturation, display encode
# ---------------------------------------------------------------------------


def apply_dye_matrix_highlight_desat(
    rgb_linear: np.ndarray, export_cfg: Mapping[str, Any]
) -> np.ndarray:
    """Calibrated dye matrix + smooth highlight chroma roll-off -> linear [0,1]."""
    arr = np.maximum(_as_rgb_array(rgb_linear), 0.0)
    matrix = np.asarray(export_cfg["dyeMatrix3x3"], dtype=np.float64)
    arr = arr @ matrix.T
    arr = np.maximum(arr, 0.0)
    start = float(export_cfg.get("highlightDesatStart", 0.6))
    strength = float(export_cfg.get("highlightDesatStrength", 0.0))
    if strength > 0.0:
        y = np.clip(_luma(arr), 0.0, None)
        t = _smoothstep(start, 1.0, y)
        amount = (t * strength)[..., None] if np.ndim(t) == 2 else t * strength
        arr = arr + (np.clip(y, 0.0, 1.0)[..., None] - arr) * amount
    return np.clip(arr, 0.0, 1.0)


# ---------------------------------------------------------------------------
# Step 2: Light Analysis
# ---------------------------------------------------------------------------


@dataclass
class LightAnalysis:
    ev100: float
    adapting_luminance: float
    log_average_key: float
    key_stops: float
    mean_luma: float
    median_luma: float
    backlight_fraction: float
    high_key_fraction: float
    specular_fraction: float
    zone_weights: list[float]
    zone_centers_stops: list[float]
    illuminant_xy: tuple[float, float]
    illuminant_rgb: tuple[float, float, float]
    illuminant_kelvin: float

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def analyze_light(
    rgb_linear: np.ndarray, timing_cfg: Mapping[str, Any] | None = None
) -> LightAnalysis:
    """Compute EV100, adapting luminance, key, zone weights, illuminant estimate."""
    arr = np.maximum(_as_rgb_array(rgb_linear), 0.0)
    timing = dict(timing_cfg or {})
    boundaries = np.asarray(timing.get("zoneBoundariesStops", DEFAULT_ZONE_BOUNDARIES), dtype=np.float64)
    centers = np.asarray(timing.get("zoneCentersStops", DEFAULT_ZONE_CENTERS), dtype=np.float64)
    luma = _luma(arr)
    n = luma.size
    mean_luma = float(luma.mean())
    median_luma = float(np.median(luma))
    log_average_key = float(np.exp(np.mean(np.log(np.maximum(luma, 1e-6)))))
    key_stops = float(math.log2(max(log_average_key, 1e-6) / MID_GRAY))
    adapting_luminance = max(log_average_key * LUMINANCE_SCALE_CD, 1e-4)
    ev100 = float(math.log2(adapting_luminance * 100.0 / 12.5))

    stops = np.log2(np.maximum(luma, 1e-6) / MID_GRAY)
    zone_idx = np.digitize(stops, boundaries, right=False)
    zone_idx = np.clip(zone_idx, 0, len(centers) - 1)
    counts = np.bincount(zone_idx.ravel(), minlength=len(centers)).astype(np.float64)
    zone_weights = counts / max(counts.sum(), 1.0)

    backlight_fraction = float(
        np.mean((luma > 4.0 * (median_luma + 1e-4)) & (luma > 0.25))
    )
    high_key_fraction = float(np.mean(luma > 0.45))
    specular_fraction = float(np.mean(luma > 1.0))

    # Illuminant estimate: saturation-weighted gray-world over unclipped diffuse
    # pixels (near-neutral pixels carry the most weight; strongly coloured
    # subjects are suppressed). Falls back to Shades-of-Gray p=6 when a scene
    # contains almost nothing neutral.
    valid = (luma > 0.04) & (luma < 0.95)
    if int(valid.sum()) < 8:
        valid = (luma > 1e-4) & (luma < 1.5)
    if int(valid.sum()) < 1:
        valid = np.ones_like(luma, dtype=bool)
    samples = np.maximum(arr[valid], 0.0)
    sat_ratio = (samples.max(axis=1) + 1e-6) / (samples.min(axis=1) + 1e-6)
    weights = np.exp(-(((sat_ratio - 1.0) / 0.8) ** 2))
    if float(weights.sum()) < 8.0:
        weights = np.ones_like(sat_ratio)
    illum_est = (samples * weights[:, None]).sum(axis=0) / max(float(weights.sum()), 1e-9)
    mean_rgb_safe = np.maximum(illum_est, 1e-6)
    xyz = SRGB_TO_XYZ_D65 @ mean_rgb_safe
    xyz_sum = max(float(xyz.sum()), 1e-9)
    xy = (float(xyz[0] / xyz_sum), float(xyz[1] / xyz_sum))
    xy = (float(np.clip(xy[0], 0.22, 0.45)), float(np.clip(xy[1], 0.24, 0.44)))
    illum_rgb = mean_rgb_safe / mean_rgb_safe[1]
    kelvin = estimate_cct_from_xy(xy)

    return LightAnalysis(
        ev100=ev100,
        adapting_luminance=float(adapting_luminance),
        log_average_key=log_average_key,
        key_stops=key_stops,
        mean_luma=mean_luma,
        median_luma=median_luma,
        backlight_fraction=backlight_fraction,
        high_key_fraction=high_key_fraction,
        specular_fraction=specular_fraction,
        zone_weights=[float(w) for w in zone_weights],
        zone_centers_stops=[float(c) for c in centers],
        illuminant_xy=xy,
        illuminant_rgb=(float(illum_rgb[0]), float(illum_rgb[1]), float(illum_rgb[2])),
        illuminant_kelvin=kelvin,
    )


# ---------------------------------------------------------------------------
# Step 3: Lab timing
# ---------------------------------------------------------------------------


def compute_auto_exposure_offset(analysis: LightAnalysis, timing_cfg: Mapping[str, Any]) -> float:
    """Zone-weighted automatic negative exposure offset in stops."""
    key_weight = float(timing_cfg.get("keyWeight", 0.5))
    spec_boost = float(timing_cfg.get("specularBoostStops", 0.5))
    high_pull = float(timing_cfg.get("highKeyPullStops", 0.25))
    zone_weights = np.asarray(analysis.zone_weights, dtype=np.float64)
    centers = np.asarray(analysis.zone_centers_stops, dtype=np.float64)
    # Weighted camera key: blend measured log-average key with the 7-zone key,
    # keeping neutral charts anchored near 0 EV.
    zone_key = float(np.dot(zone_weights, centers) / max(zone_weights.sum(), 1e-9))
    key = 0.65 * float(np.clip(analysis.key_stops, -3.5, 3.5)) + 0.35 * float(
        np.clip(zone_key, -3.5, 3.5)
    )
    lift = spec_boost * min(1.0, 4.0 * analysis.specular_fraction + 2.0 * analysis.backlight_fraction)
    pull = high_pull * min(1.0, 2.0 * analysis.high_key_fraction)
    return float(np.clip(-key_weight * key + lift - pull, -2.0, 2.0))


def compute_auto_printer_lights(
    neg_density: np.ndarray,
    analysis: LightAnalysis,
    timing_cfg: Mapping[str, Any],
) -> list[int]:
    """Auto R/G/B printer lights (0..50) to trim interlayer density balance."""
    arr = np.asarray(neg_density, dtype=np.float64)
    luma = _luma(np.maximum(arr, 0.0))
    mid_mask = (luma > 0.6) & (luma < 2.4)
    if int(mid_mask.sum()) < 16:
        mid_mask = np.ones(arr.shape[:2], dtype=bool)
    means = arr[mid_mask].mean(axis=0)
    gain = float(timing_cfg.get("printerLightTrimGain", 3.5))
    # Channel with higher negative density prints brighter; raise its light to darken.
    trims = gain * (means - means[1])
    trims = np.clip(trims, -6.0, 6.0)
    lights = PRINTER_LIGHT_NEUTRAL + np.rint(trims)
    return [int(np.clip(v, PRINTER_LIGHT_MIN, PRINTER_LIGHT_MAX)) for v in lights]


def resolve_illuminant_xy(
    overrides: Mapping[str, Any], analysis: LightAnalysis
) -> tuple[float, float]:
    if overrides.get("scene_illuminant_xy") is not None:
        xy = overrides["scene_illuminant_xy"]
        return float(xy[0]), float(xy[1])
    if overrides.get("scene_illuminant_kelvin") is not None:
        return cct_to_xy(float(overrides["scene_illuminant_kelvin"]))
    return analysis.illuminant_xy


# ---------------------------------------------------------------------------
# Full 15-step pipeline
# ---------------------------------------------------------------------------


def render_film_v2(
    rgb_linear: np.ndarray,
    stock: str | Path | Mapping[str, Any],
    overrides: Mapping[str, Any] | None = None,
    seed: int = 0,
    return_trace: bool = False,
) -> dict[str, Any]:
    """Run the complete 15-step Film V2 pipeline on a linear sRGB frame.

    ``overrides`` supports full manual Lab override mode:
      ``neg_exposure_ev``, ``printer_lights`` (R,G,B 0..50),
      ``print_contrast``, ``print_saturation``, ``halation_scale``,
      ``grain_scale``, ``grain_seed``, ``scene_illuminant_xy``,
      ``scene_illuminant_kelvin``, ``print_stock`` ("kodak2383"/"fuji3513"),
      ``negative_fade`` (bool), ``print_fade`` (bool), ``light_analysis``
      (LightAnalysis override for deterministic parity vectors).

    Returns a dict with ``display`` (final sRGB float32 in [0,1]), ``linear``
    (pre-OETF float32), ``analysis``, ``timing`` and, when ``return_trace`` is
    true, ``trace`` containing every intermediate stage.
    """
    ov = dict(overrides or {})
    profile = load_film_stock(stock)
    arr = np.maximum(_as_rgb_array(rgb_linear), 0.0)
    height, width = arr.shape[0], arr.shape[1]
    timing_cfg = dict(profile.get("timing", {}))
    sensor_cfg = dict(profile["sensor"])
    halation_cfg = dict(profile["halation"])
    neg_cfg = dict(profile["negativeCurve"])
    dir_cfg = dict(profile["dirCoupler"])
    grain_cfg = dict(profile["grain"])
    neg_fade_cfg = dict(profile["negativeFade"])
    print_cfg = dict(profile["printStock"])
    if ov.get("print_stock") is not None:
        print_cfg = load_print_stock(str(ov["print_stock"]))
    print_fade_cfg = dict(profile["printFade"])
    viewing_cfg = dict(profile["viewing"])
    perceptual_cfg = dict(profile["perceptual"])
    export_cfg = dict(profile["export"])
    if ov.get("negative_fade") is not None:
        neg_fade_cfg["enabled"] = bool(ov["negative_fade"])
    if ov.get("print_fade") is not None:
        print_fade_cfg["enabled"] = bool(ov["print_fade"])

    clip_level = float(sensor_cfg.get("clipLevel", 1.0))
    headroom = float(sensor_cfg.get("clipExtensionHeadroom", 16.0))

    # --- Step 2: Light analysis -------------------------------------------
    analysis_override = ov.get("light_analysis")
    if isinstance(analysis_override, LightAnalysis):
        analysis = analysis_override
    elif isinstance(analysis_override, Mapping):
        analysis = LightAnalysis(**analysis_override)
    else:
        analysis = analyze_light(arr, timing_cfg)

    # --- Step 3: Lab timing (auto with manual override) --------------------
    auto_ev = compute_auto_exposure_offset(analysis, timing_cfg)
    neg_ev = float(ov["neg_exposure_ev"]) if ov.get("neg_exposure_ev") is not None else auto_ev
    print_contrast = (
        float(ov["print_contrast"])
        if ov.get("print_contrast") is not None
        else float(timing_cfg.get("printContrast", 1.0))
    )
    print_saturation = (
        float(ov["print_saturation"])
        if ov.get("print_saturation") is not None
        else float(timing_cfg.get("printSaturation", 1.0))
    )
    halation_scale = float(ov.get("halation_scale", 1.0))
    grain_scale = float(ov.get("grain_scale", 1.0))
    grain_seed = int(ov.get("grain_seed", seed))

    # --- Step 4: CAT16 + sensor clip neutralization ------------------------
    scene_xy = resolve_illuminant_xy(ov, analysis)
    adapted = apply_cat16(
        arr,
        scene_xy=scene_xy,
        balance_kelvin=float(profile["balanceKelvin"]),
        degree_factor=float(profile["cat16DegreeFactor"]),
        adapting_luminance=analysis.adapting_luminance,
    )
    neutralized = neutralize_sensor_clip(
        adapted, clip_level=clip_level, strength=float(sensor_cfg.get("neutralizeStrength", 0.55))
    )

    # --- Step 5: Virtual exposure + sensor clip extension ------------------
    exposed = apply_virtual_exposure(neutralized, neg_ev, clip_level=clip_level, headroom=headroom)

    # --- Step 6: Halation ---------------------------------------------------
    if halation_scale != 1.0:
        hal_cfg_eff = dict(halation_cfg)
        hal_cfg_eff["strength"] = float(halation_cfg["strength"]) * halation_scale
    else:
        hal_cfg_eff = halation_cfg
    # Frame-ratio kernel: the frame used for the radius is the input width.
    halated = apply_halation(exposed, hal_cfg_eff, width_px=width)

    # --- Step 7: Negative H&D curves ----------------------------------------
    density = negative_curve(halated, neg_cfg)

    # --- Step 8: DIR couplers ------------------------------------------------
    density_dir = apply_dir_couplers(density, dir_cfg, neg_cfg)

    # --- Step 9: Physical grain ----------------------------------------------
    density_grain = apply_grain(
        density_dir, grain_cfg, seed=grain_seed, grain_scale=grain_scale
    )

    # --- Step 10: Negative fade ----------------------------------------------
    density_faded = apply_negative_fade(density_grain, neg_fade_cfg)

    # --- Step 3b: printer lights (auto from negative density or manual) ------
    if ov.get("printer_lights") is not None:
        printer_lights = [int(v) for v in ov["printer_lights"]]
    else:
        printer_lights = compute_auto_printer_lights(density_faded, analysis, timing_cfg)

    # --- Step 11: Print stage ------------------------------------------------
    d_print = print_density(
        density_faded, print_cfg, printer_lights=printer_lights, contrast=print_contrast
    )

    # --- Step 12: Print dye fade ---------------------------------------------
    d_print_faded, transmittance = apply_print_fade(d_print, print_fade_cfg)

    # --- Step 13: Viewing conditions -----------------------------------------
    viewed = apply_viewing(transmittance, viewing_cfg, width_px=width)

    # --- Step 14: Hunt effect in Oklab ---------------------------------------
    perceived = np.maximum(
        apply_hunt_oklab(viewed, perceptual_cfg, saturation=print_saturation), 0.0
    )

    # --- Step 15: Dye matrix + highlight desat + sRGB encode ------------------
    linear_out = apply_dye_matrix_highlight_desat(perceived, export_cfg)
    display = srgb_oetf(linear_out)

    timing_summary = {
        "auto_neg_exposure_ev": auto_ev,
        "neg_exposure_ev": neg_ev,
        "printer_lights": printer_lights,
        "print_contrast": print_contrast,
        "print_saturation": print_saturation,
        "print_stock_family": print_cfg["family"],
        "halation_scale": halation_scale,
        "grain_scale": grain_scale,
        "grain_seed": grain_seed,
        "scene_illuminant_xy": list(scene_xy),
    }

    result: dict[str, Any] = {
        "display": display.astype(np.float32),
        "linear": linear_out.astype(np.float32),
        "analysis": analysis,
        "timing": timing_summary,
    }
    if return_trace:
        result["trace"] = {
            "input_linear": arr,
            "cat16": adapted,
            "neutralized": neutralized,
            "exposed": exposed,
            "halated": halated,
            "neg_density": density,
            "neg_density_dir": density_dir,
            "neg_density_grain": density_grain,
            "neg_density_faded": density_faded,
            "print_density": d_print,
            "print_density_faded": d_print_faded,
            "transmittance": transmittance,
            "viewed": viewed,
            "perceived": perceived,
            "linear_out": linear_out,
            "display": display,
            "scene_xy": scene_xy,
            "cat16_degree": adaptation_degree(
                float(profile["cat16DegreeFactor"]), analysis.adapting_luminance
            ),
        }
    return result


# ---------------------------------------------------------------------------
# Synthetic test target & 4-stock comparison chart
# ---------------------------------------------------------------------------

# 24-patch Macbeth ColorChecker (sRGB 8-bit reference values, linearized via EOTF)
COLORCHECKER_SRGB8 = [
    (115, 82, 68), (194, 150, 130), (98, 122, 157), (87, 108, 67),
    (133, 128, 177), (103, 189, 170), (214, 126, 44), (80, 91, 166),
    (193, 90, 99), (94, 60, 108), (157, 188, 64), (224, 163, 46),
    (56, 61, 150), (70, 148, 73), (175, 54, 60), (231, 199, 31),
    (187, 86, 149), (8, 133, 161), (243, 243, 242), (200, 200, 200),
    (160, 160, 160), (122, 122, 121), (85, 85, 85), (52, 52, 52),
]


def _font_path(candidates: Iterable[str]) -> str | None:
    for candidate in candidates:
        if Path(candidate).exists():
            return candidate
    return None


def _load_chart_font(size: int, bold: bool = False, mono: bool = False):
    from PIL import ImageFont

    candidates = _CHART_MONO_CANDIDATES if mono else (_CHART_FONT_BOLD_CANDIDATES if bold else _CHART_FONT_CANDIDATES)
    path = _font_path(candidates) or _font_path(_CHART_FONT_CANDIDATES)
    if path is None:
        return ImageFont.load_default()
    return ImageFont.truetype(path, size=size)


def make_film_test_target(width: int = 480, height: int = 360) -> np.ndarray:
    """Synthetic linear-RGB test target for Film V2 visual inspection.

    Layout (top -> bottom):
      * Left: 24-patch ColorChecker (6 x 4)
      * Right: two skin-tone ramps (warm & deep) + saturated primaries strip
      * Middle band: 11-step neutral grayscale ramp (linear 0.01 .. 1.0)
      * Bottom band: near-black strip with a bright tungsten light bulb
        (linear 24.0, for halation), a red neon point (14, 0.8, 0.5), and a
        cool LED (0.8, 2.0, 6.0), plus muted teal/olive/amber patches.
    """
    w, h = int(width), int(height)
    img = np.full((h, w, 3), 0.012, dtype=np.float64)

    # --- ColorChecker: x in [2%, 49%], y in [3%, 55%] ------------------------
    cc_x0, cc_x1 = int(0.02 * w), int(0.49 * w)
    cc_y0, cc_y1 = int(0.03 * h), int(0.55 * h)
    cell_w = (cc_x1 - cc_x0) / 6.0
    cell_h = (cc_y1 - cc_y0) / 4.0
    for idx, srgb8 in enumerate(COLORCHECKER_SRGB8):
        row, col = divmod(idx, 6)
        y0 = int(cc_y0 + row * cell_h + 2)
        y1 = int(cc_y0 + (row + 1) * cell_h - 2)
        x0 = int(cc_x0 + col * cell_w + 2)
        x1 = int(cc_x0 + (col + 1) * cell_w - 2)
        lin = srgb_eotf(np.asarray(srgb8, dtype=np.float64) / 255.0)
        img[y0:y1, x0:x1] = lin

    # --- Right column: skin-tone gradients + primaries ------------------------
    rx0, rx1 = int(0.52 * w), int(0.98 * w)
    ry0, ry1 = int(0.03 * h), int(0.34 * h)
    n_rows = 2
    row_h = (ry1 - ry0) // n_rows
    skin_lights = [
        (0.86, 0.60, 0.46),  # light skin
        (0.62, 0.36, 0.24),  # warm tan
        (0.38, 0.21, 0.13),  # deep brown
        (0.18, 0.09, 0.06),  # dark skin
    ]
    for r in range(n_rows):
        y0 = ry0 + r * row_h + 2
        y1 = ry0 + (r + 1) * row_h - 2
        t = np.linspace(0.0, 1.0, rx1 - rx0)[None, :, None]
        a = np.asarray(skin_lights[2 * r], dtype=np.float64)
        b = np.asarray(skin_lights[2 * r + 1], dtype=np.float64)
        grad_srgb = a * (1.0 - t) + b * t
        # gradient runs dark -> light; encode as sRGB values then linearize
        img[y0:y1, rx0:rx1] = srgb_eotf(grad_srgb) * np.ones((y1 - y0, 1, 1))

    # Primaries / secondaries strip
    sy0, sy1 = int(0.36 * h), int(0.52 * h)
    swatches = [
        (0.80, 0.08, 0.06), (0.06, 0.62, 0.16), (0.08, 0.14, 0.75),
        (0.85, 0.72, 0.06), (0.08, 0.66, 0.72), (0.72, 0.10, 0.62),
    ]
    sw = (rx1 - rx0) / len(swatches)
    for i, col in enumerate(swatches):
        x0 = int(rx0 + i * sw + 2)
        x1 = int(rx0 + (i + 1) * sw - 2)
        img[sy0 + 2 : sy1 - 2, x0:x1] = srgb_eotf(np.asarray(col, dtype=np.float64))

    # --- Middle band: neutral grayscale ramp (11 steps) ----------------------
    gy0, gy1 = int(0.575 * h), int(0.70 * h)
    gx0, gx1 = int(0.02 * w), int(0.98 * w)
    steps = np.geomspace(0.012, 1.0, 11)
    step_w = (gx1 - gx0) / len(steps)
    for i, val in enumerate(steps):
        x0 = int(gx0 + i * step_w + 1)
        x1 = int(gx0 + (i + 1) * step_w - 1)
        img[gy0:gy1, x0:x1] = val

    # --- Bottom band: night strip with specular emitters ----------------------
    by0, by1 = int(0.725 * h), int(0.975 * h)
    img[by0:by1, 0:w] = np.array([0.006, 0.008, 0.012])
    # Muted color blocks
    blocks = [
        (0.045, 0.085, 0.085),  # deep teal
        (0.085, 0.075, 0.035),  # olive
        (0.095, 0.050, 0.022),  # amber
        (0.025, 0.035, 0.075),  # midnight blue
    ]
    block_w = int((0.56 * w) / len(blocks))
    for i, col in enumerate(blocks):
        x0 = 6 + i * block_w + 3
        x1 = 6 + (i + 1) * block_w - 3
        img[by0 + 8 : by1 - 8, x0:x1] = col

    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)

    def _add_emitter(cx: float, cy: float, radius: float, rgb: Sequence[float], skirt: float = 0.10):
        # Crisp practical light source: sharp core + tiny optical skirt (kept
        # minimal so the film pipeline's own halation dominates the halo).
        d = np.hypot(xx - cx, yy - cy)
        core = np.exp(-((d / radius) ** 4) * 0.7)
        ring = skirt * np.exp(-(d / (radius * 1.7)) ** 2)
        wgt = core + ring
        img[:, :, 0] += wgt * rgb[0]
        img[:, :, 1] += wgt * rgb[1]
        img[:, :, 2] += wgt * rgb[2]

    cy_b = 0.5 * (by0 + by1)
    # Tungsten practical bulb (drives halation strongly)
    _add_emitter(0.68 * w, cy_b, 0.022 * w, (26.0, 18.0, 9.5), skirt=0.12)
    # Small white specular point
    _add_emitter(0.765 * w, cy_b - 0.04 * h, 0.009 * w, (36.0, 36.0, 36.0), skirt=0.08)
    # Cool LED point
    _add_emitter(0.85 * w, cy_b + 0.045 * h, 0.010 * w, (10.0, 24.0, 28.0), skirt=0.08)
    # Red neon
    _add_emitter(0.925 * w, cy_b - 0.01 * h, 0.011 * w, (28.0, 1.2, 0.8), skirt=0.10)

    return np.clip(img, 0.0, 64.0).astype(np.float32)


def _up_to_uint8(display: np.ndarray, dither_seed: int | None = None) -> np.ndarray:
    arr = np.clip(np.asarray(display, dtype=np.float64), 0.0, 1.0)
    if dither_seed is not None:
        rng = np.random.default_rng(dither_seed)
        arr = np.clip(arr + (rng.random(arr.shape) - 0.5) / 255.0, 0.0, 1.0)
    return (arr * 255.0 + 0.5).astype(np.uint8)


def render_film_stocks_chart(
    output_path: str | Path | None = None,
    cell_width: int = 560,
    cell_height: int = 420,
    grain_scale: float = 1.0,
) -> Path:
    """Render the 4-stock Film V2 comparison chart PNG and return its path."""
    from PIL import Image, ImageDraw

    out_path = Path(output_path) if output_path else CHART_DIR / "film_v2_stocks_chart.png"
    out_path.parent.mkdir(parents=True, exist_ok=True)

    stock_ids = [
        "vision3_500t_2383",
        "vision3_250d_2383",
        "vision3_500t_3513",
        "archival_faded_print",
    ]
    target = make_film_test_target(cell_width, cell_height)

    pad = 28
    gap = 22
    header_h = 86
    label_h = 70
    sw, sh = cell_width, cell_height
    grid_w = 2 * sw + gap
    grid_h = 2 * (sh + label_h) + gap
    canvas_w = grid_w + 2 * pad
    canvas_h = header_h + grid_h + pad + 26

    obsidian = (9, 9, 11)
    white = (245, 245, 247)
    secondary = (160, 163, 170)
    amber = (245, 166, 35)
    canvas = Image.new("RGB", (canvas_w, canvas_h), obsidian)
    draw = ImageDraw.Draw(canvas)

    f_title = _load_chart_font(30, bold=True)
    f_sub = _load_chart_font(13)
    f_lens = _load_chart_font(19, bold=True)
    f_mono = _load_chart_font(13, mono=True)
    f_mono_small = _load_chart_font(12, mono=True)
    f_small = _load_chart_font(12)

    draw.text((pad, 20), "CineGlass Film V2 - Launch Stock Comparison", font=f_title, fill=white)
    draw.text(
        (pad, 58),
        "Linear sRGB -> Light Analysis -> CAT16 -> Virtual Exposure -> Halation -> Negative H&D (gamma 0.60) -> DIR -> sqrt(D) Grain -> 2383/3513 Print -> Viewing -> Oklab Hunt -> Dye Export",
        font=f_sub,
        fill=secondary,
    )

    for idx, stock_id in enumerate(stock_ids):
        profile = load_film_stock(stock_id)
        rendered = render_film_v2(
            target,
            profile,
            overrides={"grain_scale": grain_scale, "grain_seed": 4242 + idx},
            seed=4242 + idx,
        )
        disp = rendered["display"]
        timing = rendered["timing"]
        analysis = rendered["analysis"]
        cell = Image.fromarray(_up_to_uint8(disp, dither_seed=100 + idx), mode="RGB")

        col, row = idx % 2, idx // 2
        x0 = pad + col * (sw + gap)
        y0 = header_h + row * (sh + label_h + gap)
        canvas.paste(cell, (x0, y0))

        # thin border
        draw.rectangle([x0 - 1, y0 - 1, x0 + sw, y0 + sh], outline=(52, 54, 60), width=1)

        ly = y0 + sh + 8
        draw.text((x0, ly), profile["displayName"], font=f_lens, fill=white)
        badge = profile["shortBadge"]
        badge_w = int(draw.textlength(badge, font=f_mono)) + 16
        draw.rounded_rectangle(
            [x0 + sw - badge_w, ly + 1, x0 + sw, ly + 24], radius=5, fill=(32, 28, 18), outline=amber
        )
        draw.text((x0 + sw - badge_w + 8, ly + 5), badge, font=f_mono, fill=amber)

        lights = timing["printer_lights"]
        info1 = (
            f"{profile['balanceKelvin']:.0f}K | {timing['print_stock_family']} | "
            f"EV {timing['neg_exposure_ev']:+.2f} (auto {timing['auto_neg_exposure_ev']:+.2f}) | "
            f"Lights {lights[0]}/{lights[1]}/{lights[2]}"
        )
        neg_fade = "ON" if profile["negativeFade"]["enabled"] else "off"
        print_fade = "ON" if profile["printFade"]["enabled"] else "off"
        hal = profile["halation"]
        gr = profile["grain"]["sigmaRGB"][1]
        info2 = (
            f"EV100 {analysis.ev100:.1f} | Key {analysis.key_stops:+.2f} | Spec {analysis.specular_fraction * 100:.1f}% | "
            f"Hal {hal['strength']:.2f}/{hal['radiusFraction'] * 100:.1f}% | Gr {gr:.4f} | Fade N:{neg_fade} P:{print_fade}"
        )
        draw.text((x0, ly + 27), info1, font=f_mono_small, fill=white)
        draw.text((x0, ly + 47), info2, font=f_mono_small, fill=secondary)

    footer = (
        "Target: 24-patch ColorChecker, skin-tone ramps, primaries, 11-step neutral ramp, dark strip with tungsten bulb + RGB emitters (halation). "
        "Grain enabled (fixed seed); outputs are final sRGB display encodes."
    )
    draw.text((pad, canvas_h - 24), footer, font=f_small, fill=secondary)
    canvas.save(out_path, format="PNG", optimize=True)
    return out_path


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Render the CineGlass Film V2 4-stock comparison chart.")
    parser.add_argument("--out", default=None, help="Output PNG path (default: build/stage3_charts/film_v2_stocks_chart.png)")
    parser.add_argument("--width", type=int, default=560)
    parser.add_argument("--height", type=int, default=420)
    parser.add_argument("--grain-scale", type=float, default=1.0)
    args = parser.parse_args(argv)
    path = render_film_stocks_chart(args.out, args.width, args.height, args.grain_scale)
    print(f"Wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
