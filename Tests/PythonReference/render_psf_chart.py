"""CineGlass dual-sign chromatic RGB PSF model + contact-sheet generator (Stage 3).

Golden reference for Stage 7 (``PSFBaker`` + ``PSFBaker.metal``) and Stage 8
(``CoCAndTileBounds.metal``) from ``PLAN.md`` Section 4.2.

Physical model
--------------
* Three spectral channels: **R = 656 nm, G = 587 nm, B = 486 nm**.
* Open-pupil coordinates ``(v, u)`` in units of the open-stop entrance pupil
  radius (``u`` = radial outward direction, displayed as "up" so the top of
  every bokeh ball points toward the outer frame edge).
* Aperture factor ``a = physicalMinAperture / aperture`` shrinks the iris
  ellipse inside the fixed mechanical baffles as the lens stops down.
* Independent front-defocus (``CoC < 0``) and rear-defocus (``CoC > 0``)
  pupils: the front sign uses ``frontBaffleClip`` and the front baffle
  geometry, the rear sign uses ``rearBaffleClip`` and the rear geometry
  (the mechanical occlusion literally flips across focus).
* **LoCA**: wavelength-dependent radial disk scaling. Front bokeh: red and
  blue extend beyond green (violet/magenta outer rim); rear bokeh: green
  extends beyond blue (green / yellow-green outer rim). Driven by
  ``locaShiftDiopters`` and strongly suppressed on the Q3 43 APO.
* **Lateral CA**: corner-dependent radial shift of R outward (+u) and B
  inward (-u) along the field vector, producing yellow/blue fringes on
  clipped arcs.
* **Seidel aberrations**: radial spherical aberration ``W040`` (signed gain
  per sign), primary coma ``W131`` (``dv = 2 k u v``, ``du = k (3u^2 + v^2 -
  a^2)``, giving the characteristic dense head + feathered tail), and
  field-dependent astigmatism elongation from ``astigmatismRatio``.
* **Mechanical clipping**: superellipse / regular-polygon baffle opening
  with optional crescent carve; pupil shift grows as ``h^fieldPower`` so
  stopping down naturally removes cat's-eye clipping, coma flare and LoCA.
* Strict per-channel normalization: ``sum(R) = sum(G) = sum(B) = 1``.

Stage 8 physical signed CoC:
    CoC_mm(z) = f_eq^2 / (N_eq (z_f - f_eq)) * (z - z_f) / z
    CoC_px    = CoC_mm * W_px / 36.0
which yields the exact entrance-pupil bokeh diameter ratio at 1/40 subject
magnification (``CoC_mm = (f_eq / N_eq) * m``).
"""

from __future__ import annotations

import argparse
import json
import math
import textwrap
from functools import lru_cache
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

import numpy as np
from scipy.ndimage import gaussian_filter, shift as nd_shift

# ---------------------------------------------------------------------------
# Paths & constants
# ---------------------------------------------------------------------------

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[1]
LENS_PROFILES_DIR = REPO_ROOT / "Resources" / "LensProfiles"
CHART_DIR = REPO_ROOT / "build" / "stage3_charts"

WAVELENGTHS_NM = {"R": 656.0, "G": 587.0, "B": 486.0}
# Signed front/rear chromatic radial scaling gained per diopter of LoCA.
LOCA_RADIUS_GAIN = 0.125
# Lateral CA geometry: R shifted outward, B inward at the corner.
LATERAL_CA_GAIN = 0.030
LATERAL_FIELD_POWER = 1.8
APERTURE_SPHERICAL_EXP = 1.25
APERTURE_COMA_EXP = 1.25
APERTURE_LOCA_EXP = 1.0
APERTURE_LATERAL_EXP = 0.25
APERTURE_GLOW_EXP = 0.70

ATLAS_COLS = 13
ATLAS_ROWS = 8
ATLAS_CELL_SIZE = 49

LENS_ROSTER = [
    "hc_50_f35",
    "hc_80_f28",
    "hc_150_f32",
    "leica_q_28_f17",
    "leica_q3_43_f2",
    "batis_85_f18",
]

FIELD_HEIGHTS = [0.0, 0.30, 0.50, 0.70, 0.85, 0.97]

SIGN_FRONT = -1
SIGN_REAR = 1

_SIGN_DEFAULTS: dict[str, dict[str, Any]] = {
    "front": {
        "shiftGain": 0.66,
        "clipAngleDeg": 90.0,
        "fieldPower": 1.5,
        "irisElongation": 0.0,
        "baffleScale": 1.11,
        "baffleAspect": 1.0,
        "baffleRoundness": 2.0,
        "baffleFacets": 0,
        "crescentCarve": 0.0,
        "crescentOffset": 0.90,
        "crescentOffsetV": 0.0,
        "crescentRadius": 0.65,
        "crescentStartField": 0.0,
        "crescentEndField": 0.0,
        "sphericalGain": 0.0,
        "comaGain": 0.0,
        "comaStartField": 0.3,
        "comaEndField": 1.0,
        "glowStrength": 0.0,
        "glowStartField": 0.5,
        "glowPeakField": 1.0,
        "glowEndField": 1.0,
        "glowSigma": 0.28,
        "glowDownshift": 0.30,
        "rimBias": 0.0,
        "gradU": 0.0,
        "gradV": 0.0,
        "edgeSoftness": 0.028,
        "locaGain": 1.0,
        "locaScaleRGB": [0.50, 0.0, 1.00],
        "chromaShiftU": [0.0, 0.0, 0.0],
        "chromaShiftV": [0.0, 0.0, 0.0],
    },
    "rear": {
        "shiftGain": 0.66,
        "clipAngleDeg": 90.0,
        "fieldPower": 1.5,
        "irisElongation": 0.0,
        "baffleScale": 1.11,
        "baffleAspect": 1.0,
        "baffleRoundness": 2.0,
        "baffleFacets": 0,
        "crescentCarve": 0.0,
        "crescentOffset": 0.90,
        "crescentOffsetV": 0.0,
        "crescentRadius": 0.65,
        "crescentStartField": 0.0,
        "crescentEndField": 0.0,
        "sphericalGain": 0.0,
        "comaGain": 0.0,
        "comaStartField": 0.3,
        "comaEndField": 1.0,
        "glowStrength": 0.0,
        "glowStartField": 0.5,
        "glowPeakField": 1.0,
        "glowEndField": 1.0,
        "glowSigma": 0.28,
        "glowDownshift": 0.30,
        "rimBias": 0.0,
        "gradU": 0.0,
        "gradV": 0.0,
        "edgeSoftness": 0.028,
        "locaGain": 1.0,
        "locaScaleRGB": [-0.05, 0.50, -0.40],
        "chromaShiftU": [0.0, 0.0, 0.0],
        "chromaShiftV": [0.0, 0.0, 0.0],
    },
}

_SIGNATURE_TEXT = {
    "front": {
        "hc_50_f35": "Violet rim, warm orange inner clipped arc; horizontal boat cat's-eye 70-97%",
        "hc_80_f28": "Soft bright center, violet rim; smooth narrow horizontal cat's-eye 85-97%",
        "hc_150_f32": "Uniform disk, crisp purple rim; clean faceted barrel clip 70-97%",
        "leica_q_28_f17": "Red-orange outer rim, strong asymmetric crescent / bowl 50-97%",
        "leica_q3_43_f2": "Near-APO crisp uniform disk, minimal rim tint, tight cat's-eye",
        "batis_85_f18": "Violet rim, yellow/blue lateral CA cat's-eye 85-97%",
    },
    "rear": {
        "hc_50_f35": "Yellow-green rim; flips into vertical horseshoe / shield 70-97%",
        "hc_80_f28": "Creamy soft-edged disk, green rim; remarkably round to 97%",
        "hc_150_f32": "Large creamy uniform disk, yellow-green rim, gentle wide oval 97%",
        "leica_q_28_f17": "Cyan-green rim, pronounced lower coma skirt ('jellyfish') 30-97%",
        "leica_q3_43_f2": "Ultra-clean APO disk, subtle feathered lower glow 50-85%, slim cat's-eye",
        "batis_85_f18": "Largest ball, green rim, flat-bottomed D-dome clip 70-97%",
    },
}


# ---------------------------------------------------------------------------
# Lens profile loading
# ---------------------------------------------------------------------------


@lru_cache(maxsize=32)
def load_lens(lens: str | Path) -> dict[str, Any]:
    """Load a lens profile JSON by id or path (cached, read-only by convention)."""
    if isinstance(lens, Mapping):
        return dict(lens)  # type: ignore[arg-type]
    path = Path(lens)
    if not path.exists():
        path = LENS_PROFILES_DIR / f"{lens}.json"
    with path.open("r", encoding="utf-8") as handle:
        profile = json.load(handle)
    required = (
        "id",
        "displayName",
        "engravingLabel",
        "format",
        "physicalFocalLengthMM",
        "physicalMinAperture",
        "equivalentFocalLength35mm",
        "equivalentMinAperture",
        "aspectRatioGuide",
        "bladeCount",
        "opticalPSF",
        "finishing",
    )
    missing = [key for key in required if key not in profile]
    if missing:
        raise ValueError(f"lens profile {path.name} missing keys: {missing}")
    return profile


def load_all_lenses() -> list[dict[str, Any]]:
    return [load_lens(lens_id) for lens_id in LENS_ROSTER]


def _sign_key(sign: int | str) -> str:
    if isinstance(sign, str):
        key = sign.lower()
        if key not in ("front", "rear"):
            raise ValueError(f"unknown PSF sign: {sign}")
        return key
    key = "front" if sign < 0 else "rear"
    return key


def _sign_shape(profile: Mapping[str, Any], sign_key: str) -> dict[str, Any]:
    shape = profile.get("psfShape", {}) or {}
    sign_block = shape.get(sign_key, {}) or {}
    merged = dict(_SIGN_DEFAULTS[sign_key])
    # Optional global overrides that apply to both signs.
    for key in ("glowSigma", "glowDownshift", "edgeSoftness", "baffleScale"):
        if key in shape and key not in sign_block:
            merged[key] = shape[key]
    merged.update(sign_block)
    for key in ("locaScaleRGB", "chromaShiftU", "chromaShiftV"):
        merged[key] = [float(v) for v in merged[key]]
    return merged


def _clip_strength(profile: Mapping[str, Any], sign_key: str) -> float:
    opt = profile["opticalPSF"]
    value = opt["frontBaffleClip"] if sign_key == "front" else opt["rearBaffleClip"]
    return float(np.clip(value, 0.0, 1.0))


def _smoothstep(edge0: float, edge1: float, x: float | np.ndarray) -> float | np.ndarray:
    if edge1 <= edge0 + 1e-12:
        return np.where(np.asarray(x) >= edge1, 1.0, 0.0).astype(np.float64) if np.ndim(x) else float(np.asarray(x) >= edge1)
    t = np.clip((np.asarray(x, dtype=np.float64) - edge0) / (edge1 - edge0), 0.0, 1.0)
    out = t * t * (3.0 - 2.0 * t)
    if np.ndim(x) == 0:
        return float(out)
    return out


def aperture_factor(profile: Mapping[str, Any], aperture: float | None = None) -> float:
    """Iris radius relative to open stop: ``a = physicalMinAperture / aperture``."""
    n_open = float(profile["physicalMinAperture"])
    if aperture is None:
        return 1.0
    n = float(aperture)
    if n <= 0.0:
        raise ValueError("aperture must be positive")
    return float(min(n_open / n, 1.2))


def equivalent_aperture(profile: Mapping[str, Any], aperture: float | None = None) -> float:
    """35mm-equivalent f-number at a given physical f-number (default open stop)."""
    n_open = float(profile["physicalMinAperture"])
    n = n_open if aperture is None else float(aperture)
    return float(profile["equivalentMinAperture"]) * (n / n_open)


# ---------------------------------------------------------------------------
# Pupil evaluation
# ---------------------------------------------------------------------------


def _soft_indicator(margin: np.ndarray, softness: float) -> np.ndarray:
    """Smooth 0..1 indicator from a signed inside margin (positive = inside)."""
    s = max(float(softness), 1e-4)
    t = np.clip((margin + s) / (2.0 * s), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _glow_envelope(h: float, sp: Mapping[str, Any]) -> float:
    start = float(sp["glowStartField"])
    peak = float(sp["glowPeakField"])
    end = float(sp["glowEndField"])
    if peak <= start + 1e-6:
        return 0.0
    rise = float(_smoothstep(start, peak, h))
    if end <= peak + 1e-6:
        return rise
    fall = 1.0 - float(_smoothstep(peak, end, h))
    return rise * fall


def _evaluate_pupil(
    profile: Mapping[str, Any],
    sign: int | str,
    field: float,
    aperture: float | None = None,
    pupil_samples: int = 192,
) -> dict[str, Any]:
    """Evaluate pupil transmission and ray-mapped image coordinates per channel.

    Returns a dict with the active pupil samples, soft weights, mapped image
    coordinates ``coords_v[3, N]`` / ``coords_u[3, N]`` (pupil-radius units),
    ``max_radius`` across channels (normalization), and diagnostics.
    """
    sign_key = _sign_key(sign)
    sp = _sign_shape(profile, sign_key)
    opt = profile["opticalPSF"]
    h = float(np.clip(field, 0.0, 1.0))
    a = aperture_factor(profile, aperture)
    clip_strength = _clip_strength(profile, sign_key)
    sign_num = SIGN_FRONT if sign_key == "front" else SIGN_REAR

    # --- Iris center shift caused by field-dependent pupil wander against
    # --- the fixed mechanical baffle ("flipped" front/rear occlusion).
    # clipAngleDeg: 0 = +u (outward/top -> clips the top), 90 = +v (right ->
    # clips a side -> tall vertical shape), 180 = -u (inward/bottom -> flat bottom).
    mag = clip_strength * float(sp["shiftGain"]) * (h ** float(sp["fieldPower"]))
    angle = math.radians(float(sp["clipAngleDeg"]))
    dv = mag * math.sin(angle)
    du = mag * math.cos(angle)

    # --- Projected iris ellipse (area preserving stretch) -------------------
    astig = float(opt.get("astigmatismRatio", 1.0))
    aspect = 1.0 + float(sp["irisElongation"]) * h + sign_num * 0.55 * (astig - 1.0) * h
    aspect = float(np.clip(aspect, 0.5, 2.0))
    rx = a * math.sqrt(aspect)
    ry = a / math.sqrt(aspect)

    # --- Fixed mechanical baffle opening (superellipse or regular polygon) --
    b_scale = max(float(sp["baffleScale"]), 0.5)
    b_aspect = max(float(sp["baffleAspect"]), 0.4)
    bv = b_scale * math.sqrt(b_aspect)
    bu = b_scale / math.sqrt(b_aspect)
    facets = int(sp["baffleFacets"])
    roundness = max(float(sp["baffleRoundness"]), 1.0)
    soft = float(sp["edgeSoftness"])

    # --- Pupil grid over the shifted iris bounding region -------------------
    extent = max(1.32, abs(du) + abs(dv) + 1.22 * max(rx, ry) + 0.18)
    n = int(max(pupil_samples, 48))
    axis = np.linspace(-extent, extent, n)
    vv, uu = np.meshgrid(axis, -axis)  # row 0 = +u (outward / top)

    pv = vv - dv
    pu = uu - du

    q_iris = np.sqrt((pv / rx) ** 2 + (pu / ry) ** 2)
    margin_iris = (1.0 - q_iris) * min(rx, ry)
    w_iris = _soft_indicator(margin_iris, soft)

    vs = vv / bv
    us = uu / bu
    r_s = np.hypot(vs, us)
    theta = np.arctan2(us, vs)
    if facets >= 3:
        wedge = 2.0 * math.pi / facets
        local = np.mod(theta + 0.5 * wedge, wedge) - 0.5 * wedge
        r_lim = 1.0 / np.maximum(np.cos(local), 1e-3)
    else:
        # Superellipse radial limit: |cos|^p + |sin|^p raised to -1/p.
        ct = np.abs(np.cos(theta))
        st = np.abs(np.sin(theta))
        r_lim = np.power(np.maximum(ct**roundness + st**roundness, 1e-9), -1.0 / roundness)
    margin_baffle = (r_lim - r_s) * (0.5 * (bv + bu))
    w_baffle = _soft_indicator(margin_baffle, soft)

    # --- Optional concave crescent carve from the +u (outer/top) side -------
    carve = float(np.clip(sp["crescentCarve"], 0.0, 1.0))
    if carve > 0.0:
        c_start = float(sp.get("crescentStartField", 0.0))
        c_end = float(sp.get("crescentEndField", 0.0))
        carve_gate = float(_smoothstep(c_start, c_end, h)) if c_end > c_start + 1e-6 else 1.0
        # Aperture-stop-down coupling: the crescent bowl is an open-stop
        # aberration/mechanical footprint; shrinking the iris inside the fixed
        # baffles removes it (never carves a stopped-down pupil).
        carve_gate *= float(_smoothstep(0.25, 0.85, a))
        if carve_gate > 1e-4:
            c_off = float(sp["crescentOffset"])
            c_off_v = float(sp.get("crescentOffsetV", 0.0))
            c_rad = float(sp["crescentRadius"])
            d_carve = np.hypot(vv - c_off_v, uu - c_off)
            inside_carve = _soft_indicator(c_rad - d_carve, soft)
            w_baffle = w_baffle * (1.0 - np.clip(carve, 0.0, 1.0) * carve_gate * inside_carve)

    # --- Pupil apodization (rim bias + brightness gradients) ----------------
    rho_n = np.hypot(pv, pu) / max(a, 1e-6)
    apod = (
        1.0
        + float(sp["rimBias"]) * (rho_n**2)
        + float(sp["gradU"]) * (pu / max(a, 1e-6))
        + float(sp["gradV"]) * (pv / max(a, 1e-6))
    )
    apod = np.clip(apod, 0.04, 3.0)

    iris_only_sum = float(w_iris.sum())
    w_geom = w_iris * w_baffle
    clip_fraction = 1.0 - float(w_geom.sum()) / max(iris_only_sum, 1e-9)
    w = w_geom * apod

    active = w > 1e-5
    pv_a = pv[active]
    pu_a = pu[active]
    w_a = w[active]

    # --- Spherical aberration W040 (signed per front/rear) ------------------
    rho2_n = (pv_a**2 + pu_a**2) / max(a * a, 1e-9)
    sph = (
        float(opt.get("sphericalAberration", 0.0))
        * float(sp["sphericalGain"])
        * (a ** APERTURE_SPHERICAL_EXP)
    )
    m_sph = 1.0 + sph * (rho2_n - 0.45)

    # --- Primary coma W131: radial comet mapping ----------------------------
    kappa = (
        float(opt.get("comaStrength", 0.0))
        * float(sp["comaGain"])
        * float(_smoothstep(float(sp["comaStartField"]), float(sp["comaEndField"]), h))
        * (a ** APERTURE_COMA_EXP)
    )
    coma_v = 2.0 * kappa * pu_a * pv_a
    coma_u = kappa * (3.0 * pu_a**2 + pv_a**2 - a * a)

    # --- Longitudinal CA radial scaling per channel -------------------------
    loca_gain = float(sp["locaGain"])
    u_loca = (
        LOCA_RADIUS_GAIN
        * float(opt.get("locaShiftDiopters", 0.0))
        * loca_gain
        * (0.55 + 0.45 * h)
        * (a ** APERTURE_LOCA_EXP)
    )
    loca_scale = np.asarray(sp["locaScaleRGB"], dtype=np.float64) * u_loca
    shift_u = np.asarray(sp["chromaShiftU"], dtype=np.float64) * u_loca
    shift_v = np.asarray(sp["chromaShiftV"], dtype=np.float64) * u_loca

    # --- Lateral CA (corner dispersion along the radial/outward axis) -------
    lat = (
        LATERAL_CA_GAIN
        * float(opt.get("lateralCACornerPx", 0.0))
        * (h ** LATERAL_FIELD_POWER)
        * (a ** APERTURE_LATERAL_EXP)
    )
    lat_rgb = np.array([+lat, 0.0, -lat], dtype=np.float64)

    coords_v = np.empty((3, pv_a.size), dtype=np.float64)
    coords_u = np.empty((3, pv_a.size), dtype=np.float64)
    for c in range(3):
        scale = 1.0 + loca_scale[c]
        cv = pv_a * scale + shift_v[c]
        cu = pu_a * scale + shift_u[c]
        cv = cv * m_sph + coma_v
        cu = cu * m_sph + coma_u + lat_rgb[c]
        coords_v[c] = cv
        coords_u[c] = cu

    radii = np.sqrt(coords_v**2 + coords_u**2)
    strong = w_a > 0.01 * float(w_a.max()) if w_a.size else np.zeros(0, dtype=bool)
    if np.any(strong):
        max_radius = float(radii[:, strong].max())
    else:
        max_radius = float(radii.max()) if radii.size else 1.0
    max_radius = max(max_radius, 1e-6)

    return {
        "sign": sign_key,
        "sign_num": sign_num,
        "field": h,
        "aperture": float(profile["physicalMinAperture"]) if aperture is None else float(aperture),
        "aperture_factor": a,
        "shape": sp,
        "clip_strength": clip_strength,
        "iris_shift": (dv, du),
        "iris_radii": (rx, ry),
        "weights": w_a,
        "coords_v": coords_v,
        "coords_u": coords_u,
        "max_radius": max_radius,
        "clip_fraction": float(np.clip(clip_fraction, 0.0, 1.0)),
        "glow_strength": float(sp["glowStrength"]) * _glow_envelope(h, sp) * (a ** APERTURE_GLOW_EXP),
        "aperture_factor_for_glow": a,
    }


# ---------------------------------------------------------------------------
# PSF kernel baking
# ---------------------------------------------------------------------------


def bake_psf(
    lens: str | Path | Mapping[str, Any],
    sign: int | str,
    field: float,
    aperture: float | None = None,
    size: int = 49,
    pupil_samples: int | None = None,
    apply_glow: bool = True,
) -> np.ndarray:
    """Bake a normalized ``size x size x 3`` RGB PSF kernel (float64).

    The kernel cell's inscribed radius (``size/2 - 1`` px) corresponds to the
    PSF extent ``max_radius`` (which includes LoCA, lateral CA and coma spread).
    Row 0 is the top of the ball = radially outward frame direction (+u).
    Each RGB channel sums to 1.0.
    """
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    n_samples = int(pupil_samples) if pupil_samples is not None else max(128, int(size * 2.6))
    data = _evaluate_pupil(prof, sign, field, aperture=aperture, pupil_samples=n_samples)
    weights = data["weights"]
    c_v = data["coords_v"]
    c_u = data["coords_u"]
    max_radius = data["max_radius"]

    size = int(size)
    center = 0.5 * (size - 1)
    radius_px = 0.5 * size - 1.0
    kernel = np.zeros((size * size, 3), dtype=np.float64)
    for c in range(3):
        col = center + (c_v[c] / max_radius) * radius_px
        row = center - (c_u[c] / max_radius) * radius_px
        c0 = np.floor(col).astype(np.int64)
        r0 = np.floor(row).astype(np.int64)
        fx = col - c0
        fy = row - r0
        acc = np.zeros(size * size, dtype=np.float64)
        for dr, wy in ((0, 1.0 - fy), (1, fy)):
            rr = r0 + dr
            for dc, wx in ((0, 1.0 - fx), (1, fx)):
                cc = c0 + dc
                valid = (rr >= 0) & (rr < size) & (cc >= 0) & (cc < size)
                if not np.any(valid):
                    continue
                idx = rr[valid] * size + cc[valid]
                np.add.at(acc, idx, weights[valid] * wy[valid] * wx[valid])
        kernel[:, c] = acc

    image = kernel.reshape(size, size, 3)

    # Optional feathered lower glow (Q3 43 rear, subtle Q 28 / HC 80 tails).
    g_strength = float(data["glow_strength"])
    if apply_glow and g_strength > 1e-4:
        sp = data["shape"]
        sigma_px = max(float(sp["glowSigma"]) * radius_px, 0.4)
        down_px = float(sp["glowDownshift"]) * radius_px
        g_eff = float(np.clip(g_strength, 0.0, 0.9))
        for c in range(3):
            blurred = gaussian_filter(image[..., c], sigma=sigma_px, mode="constant", cval=0.0)
            shifted = nd_shift(blurred, shift=(down_px, 0.0), order=1, mode="constant", cval=0.0)
            s = float(shifted.sum())
            if s > 1e-12:
                shifted = shifted / s
            image[..., c] = (1.0 - g_eff) * image[..., c] + g_eff * shifted

    # Strict per-channel energy normalization.
    totals = image.reshape(-1, 3).sum(axis=0)
    for c in range(3):
        if totals[c] <= 1e-12:
            # Degenerate fallback: uniform disk (should never happen for valid profiles).
            yy, xx = np.mgrid[0:size, 0:size]
            rr = np.hypot(xx - center, yy - center) / radius_px
            image[..., c] = (rr <= 1.0).astype(np.float64)
            totals[c] = image[..., c].sum()
        image[..., c] = image[..., c] / totals[c]
    return image


def psf_moments(psf: np.ndarray) -> dict[str, Any]:
    """Energy, centroid and RMS radius per channel for a normalized PSF kernel."""
    arr = np.asarray(psf, dtype=np.float64)
    size = arr.shape[0]
    center = 0.5 * (size - 1)
    radius_px = 0.5 * size - 1.0
    ys, xs = np.mgrid[0:size, 0:size]
    v = (xs - center) / radius_px
    u = -(ys - center) / radius_px
    out: dict[str, Any] = {"energy": [float(arr[..., c].sum()) for c in range(3)]}
    for name, idx in (("r", 0), ("g", 1), ("b", 2)):
        ch = arr[..., idx]
        total = max(float(ch.sum()), 1e-12)
        cv = float((ch * v).sum() / total)
        cu = float((ch * u).sum() / total)
        r2 = ((v - cv) ** 2 + (u - cu) ** 2) * ch
        out[f"centroid_{name}"] = [cv, cu]
        out[f"rms_{name}"] = float(math.sqrt(max(float(r2.sum()) / total, 0.0)))
        out[f"com_rms_{name}"] = float(math.sqrt(max(float(((v**2 + u**2) * ch).sum() / total), 0.0)))
    return out


def pupil_diagnostics(
    lens: str | Path | Mapping[str, Any],
    sign: int | str,
    field: float,
    aperture: float | None = None,
    pupil_samples: int = 160,
) -> dict[str, Any]:
    """Clipping, extent, aspect and chromatic metrics straight from the pupil."""
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    key = _sign_key(sign)
    data = _evaluate_pupil(prof, key, field, aperture=aperture, pupil_samples=pupil_samples)
    w = data["weights"]
    wsum = max(float(w.sum()), 1e-12)
    out: dict[str, Any] = {
        "sign": key,
        "field": float(np.clip(field, 0.0, 1.0)),
        "aperture_factor": data["aperture_factor"],
        "clip_fraction": data["clip_fraction"],
    }
    for ci, name in enumerate(("r", "g", "b")):
        cv = data["coords_v"][ci]
        cu = data["coords_u"][ci]
        centroid = [float((w * cv).sum() / wsum), float((w * cu).sum() / wsum)]
        rms = float(math.sqrt(float((w * (cv**2 + cu**2)).sum() / wsum)))
        out[f"centroid_{name}"] = centroid
        out[f"rms_{name}"] = rms
    # Extent/aspect on the green channel (geometric bokeh shape).
    gv = data["coords_v"][1]
    gu = data["coords_u"][1]
    strong = w > 0.02 * w.sum() / max(w.size, 1) * 10.0
    if np.any(strong):
        width = float(gv[strong].max() - gv[strong].min())
        height = float(gu[strong].max() - gu[strong].min())
    else:
        width = float(gv.max() - gv.min())
        height = float(gu.max() - gu.min())
    out["horizontal_extent"] = width
    out["vertical_extent"] = height
    out["aspect_ratio"] = float(height / max(width, 1e-6))  # >1 tall, <1 wide
    out["loca_rms_delta"] = float(
        max(out["rms_r"], out["rms_g"], out["rms_b"]) - min(out["rms_r"], out["rms_g"], out["rms_b"])
    )
    return out


# ---------------------------------------------------------------------------
# Stage 8: physical signed CoC
# ---------------------------------------------------------------------------


def signed_coc_mm(
    z_m: float,
    z_focus_m: float,
    equivalent_focal_mm: float,
    equivalent_aperture: float,
) -> float:
    """Signed geometric CoC diameter in mm on a 36 mm full-frame plane.

    ``CoC_mm = f^2 / (N (z_f - f)) * (z - z_f) / z`` (PLAN.md Section 4.2 Stage 8)
    with lengths in mm. Negative = front of focus plane (foreground blur),
    positive = behind focus plane (background blur).
    """
    f = float(equivalent_focal_mm)
    n = float(equivalent_aperture)
    zf = float(z_focus_m) * 1000.0
    if zf <= f + 1e-6:
        raise ValueError("focus distance must exceed the focal length")
    z = float(z_m)
    if math.isinf(z):
        ratio = 1.0
    else:
        z_mm = z * 1000.0
        if z_mm <= 1e-6:
            raise ValueError("subject distance must be positive")
        ratio = (z_mm - zf) / z_mm
    return (f * f) / (n * (zf - f)) * ratio


def signed_coc_px(
    z_m: float,
    z_focus_m: float,
    lens: str | Path | Mapping[str, Any],
    width_px: float,
    aperture: float | None = None,
) -> float:
    """Signed CoC diameter in pixels for a frame ``width_px`` wide."""
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    n_eq = equivalent_aperture(prof, aperture)
    coc_mm = signed_coc_mm(z_m, z_focus_m, float(prof["equivalentFocalLength35mm"]), n_eq)
    return float(coc_mm * float(width_px) / 36.0)


def entrance_pupil_diameter_mm(lens: str | Path | Mapping[str, Any], aperture: float | None = None) -> float:
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    n_eq = equivalent_aperture(prof, aperture)
    return float(prof["equivalentFocalLength35mm"]) / n_eq


def magnification_coc_diameter_mm(
    lens: str | Path | Mapping[str, Any],
    magnification: float = 1.0 / 40.0,
    aperture: float | None = None,
) -> float:
    """Physical center bokeh diameter (mm) for a background at infinity.

    At subject magnification ``m``: ``z_f = f (1 + m) / m`` so
    ``z_f - f = f / m`` and ``CoC_mm = f^2 / (N (f / m)) = (f / N) * m``,
    i.e. entrance-pupil diameter x magnification. Computed through the exact
    Stage 8 signed CoC formula at ``z -> infinity``.
    """
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    m = float(magnification)
    f_eq = float(prof["equivalentFocalLength35mm"])
    z_focus_m = f_eq * (1.0 + m) / (m * 1000.0)
    n_eq = equivalent_aperture(prof, aperture)
    return float(abs(signed_coc_mm(math.inf, z_focus_m, f_eq, n_eq)))


def center_bokeh_size_table(magnification: float = 1.0 / 40.0) -> list[dict[str, Any]]:
    """Entrance-pupil center bokeh diameters at 1/40 magnification, ascending."""
    rows: list[dict[str, Any]] = []
    for lens_id in LENS_ROSTER:
        prof = load_lens(lens_id)
        n_eq = equivalent_aperture(prof)
        f_eq = float(prof["equivalentFocalLength35mm"])
        diameter_pupil = entrance_pupil_diameter_mm(prof)
        coc_mm = magnification_coc_diameter_mm(prof, magnification)
        rows.append(
            {
                "id": lens_id,
                "engravingLabel": prof["engravingLabel"],
                "equivalentFocalLength35mm": f_eq,
                "equivalentMinAperture": n_eq,
                "entrancePupilDiameterMM": diameter_pupil,
                "centerBokehDiameterMM": coc_mm,
                "centerBokehDiameterAtWidth3000Px": coc_mm * 3000.0 / 36.0,
            }
        )
    rows.sort(key=lambda r: r["centerBokehDiameterMM"])
    smallest = rows[0]["centerBokehDiameterMM"]
    for row in rows:
        row["relativeToSmallest"] = row["centerBokehDiameterMM"] / smallest
    return rows


# ---------------------------------------------------------------------------
# Stage 7 atlas baking (13 x 8 RGBA16Float, 49 x 49 per cell)
# ---------------------------------------------------------------------------


def atlas_field_for_cell(row: int, col: int, rows: int = ATLAS_ROWS, cols: int = ATLAS_COLS) -> float:
    """Normalized field height for an atlas cell (corner cell center = 1.0)."""
    dx = (col + 0.5 - cols / 2.0) / (cols / 2.0)
    dy = (row + 0.5 - rows / 2.0) / (rows / 2.0)
    raw = math.hypot(dx, dy) / math.sqrt(2.0)
    dx_c = (cols - 0.5 - cols / 2.0) / (cols / 2.0)
    dy_c = (rows - 0.5 - rows / 2.0) / (rows / 2.0)
    corner = math.hypot(dx_c, dy_c) / math.sqrt(2.0)
    if corner <= 1e-9:
        return 0.0
    return float(np.clip(raw / corner, 0.0, 1.0))


def bake_psf_atlas(
    lens: str | Path | Mapping[str, Any],
    sign: int | str,
    cell_size: int = ATLAS_CELL_SIZE,
    cols: int = ATLAS_COLS,
    rows: int = ATLAS_ROWS,
    aperture: float | None = None,
    pupil_samples: int | None = None,
) -> np.ndarray:
    """Bake the Stage 7 ``rows x cols`` RGB(A) PSF atlas for one defocus sign.

    Output shape: ``(rows, cols, cell_size, cell_size, 4)`` float32, RGBA.
    RGB = normalized chromatic PSF (each channel sums to 1 per cell).
    A = peak-disk density metric ``max_c PSF_c * (cell/2 - 1)^2 / pi`` for
    mip/energy weighting diagnostics (not required for gather).
    """
    prof = load_lens(lens) if not isinstance(lens, Mapping) else lens
    key = _sign_key(sign)
    radius_px = 0.5 * cell_size - 1.0
    atlas = np.zeros((rows, cols, cell_size, cell_size, 4), dtype=np.float32)
    for r in range(rows):
        for c in range(cols):
            h = atlas_field_for_cell(r, c, rows=rows, cols=cols)
            kernel = bake_psf(
                prof, key, h, aperture=aperture, size=cell_size, pupil_samples=pupil_samples
            )
            atlas[r, c, ..., :3] = kernel.astype(np.float32)
            peak_metric = float(kernel.max()) * radius_px * radius_px / math.pi
            atlas[r, c, ..., 3] = np.float32(peak_metric)
    return atlas


def atlas_cell_for_field(field: float, cols: int = ATLAS_COLS, rows: int = ATLAS_ROWS) -> tuple[int, int]:
    """Nearest atlas cell (row, col) at field height along the +x frame axis."""
    h = float(np.clip(field, 0.0, 1.0))
    dx_c = (cols - 0.5 - cols / 2.0) / (cols / 2.0)
    dy_c = (rows - 0.5 - rows / 2.0) / (rows / 2.0)
    corner = math.hypot(dx_c, dy_c) / math.sqrt(2.0)
    raw = h * corner
    x_norm = raw * math.sqrt(2.0)  # along horizontal axis, dy = 0
    col = int(round(x_norm * (cols / 2.0) + cols / 2.0 - 0.5))
    row = int(round(rows / 2.0 - 0.5))
    return int(np.clip(row, 0, rows - 1)), int(np.clip(col, 0, cols - 1))


def sample_atlas_kernel(
    atlas: np.ndarray,
    field: float,
    v: np.ndarray | float,
    u: np.ndarray | float,
) -> np.ndarray:
    """Bilinear sample of the atlas PSF at normalized coords ``(v, u)``.

    ``v`` = tangential axis (right), ``u`` = radial outward axis (up/top).
    Coordinates are in unit-ball units: ``1.0`` = cell inscribed radius.
    Bilinear interpolation across the 4 surrounding atlas cells along the
    field axis (rows blended between the two center rows).
    """
    arr = np.asarray(atlas)
    rows, cols, cell, _, _ = arr.shape
    h = float(np.clip(field, 0.0, 1.0))
    dx_c = (cols - 0.5 - cols / 2.0) / (cols / 2.0)
    dy_c = (rows - 0.5 - rows / 2.0) / (rows / 2.0)
    corner = math.hypot(dx_c, dy_c) / math.sqrt(2.0)
    x_norm = h * corner * math.sqrt(2.0)
    col_f = np.clip(x_norm * (cols / 2.0) + cols / 2.0 - 0.5, 0.0, cols - 1.0)
    row_f = np.clip(rows / 2.0 - 0.5, 0.0, rows - 1.0)
    col0 = int(np.floor(col_f))
    col1 = min(col0 + 1, cols - 1)
    wc = col_f - col0
    row0 = int(np.floor(row_f))
    row1 = min(row0 + 1, rows - 1)
    wr = row_f - row0

    v_arr, u_arr = np.broadcast_arrays(np.asarray(v, dtype=np.float64), np.asarray(u, dtype=np.float64))
    center = 0.5 * (cell - 1)
    radius_px = 0.5 * cell - 1.0
    col_px = np.clip(center + v_arr * radius_px, 0.0, cell - 1.0001)
    row_px = np.clip(center - u_arr * radius_px, 0.0, cell - 1.0001)
    c0 = np.floor(col_px).astype(np.int64)
    r0 = np.floor(row_px).astype(np.int64)
    c1 = np.minimum(c0 + 1, cell - 1)
    r1 = np.minimum(r0 + 1, cell - 1)
    fc = (col_px - c0)[..., None]
    fr = (row_px - r0)[..., None]

    def _cell(cell_arr: np.ndarray) -> np.ndarray:
        a = cell_arr[r0, c0] * (1 - fc) * (1 - fr) + cell_arr[r0, c1] * fc * (1 - fr)
        b = cell_arr[r1, c0] * (1 - fc) * fr + cell_arr[r1, c1] * fc * fr
        return a + b

    k00 = _cell(arr[row0, col0, ..., :3])
    k01 = _cell(arr[row0, col1, ..., :3])
    k10 = _cell(arr[row1, col0, ..., :3])
    k11 = _cell(arr[row1, col1, ..., :3])
    out = (
        k00 * (1 - wr) * (1 - wc)
        + k01 * (1 - wr) * wc
        + k10 * wr * (1 - wc)
        + k11 * wr * wc
    )
    return out


# ---------------------------------------------------------------------------
# Chart rendering helpers
# ---------------------------------------------------------------------------

_FONT_REGULAR = (
    "C:/Windows/Fonts/segoeui.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
)
_FONT_BOLD = (
    "C:/Windows/Fonts/segoeuib.ttf",
    "C:/Windows/Fonts/seguisb.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
)
_FONT_MONO = (
    "C:/Windows/Fonts/consola.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
)

OBSIDIAN = (9, 9, 11)
PANEL = (15, 16, 20)
PANEL_BORDER = (36, 38, 46)
CELL_BG = (5, 5, 7)
OPTICAL_WHITE = (245, 245, 247)
SECONDARY = (158, 162, 172)
MUTED = (112, 116, 126)
AMBER = (245, 166, 35)


def _font(size: int, bold: bool = False, mono: bool = False):
    from PIL import ImageFont

    candidates: Iterable[str] = _FONT_MONO if mono else (_FONT_BOLD if bold else _FONT_REGULAR)
    for cand in list(candidates) + list(_FONT_REGULAR):
        if Path(cand).exists():
            return ImageFont.truetype(cand, size=size)
    return ImageFont.load_default()


def psf_to_display_rgb(
    psf: np.ndarray, center_radius: float = 0.10, gamma: float = 0.84
) -> np.ndarray:
    """Normalize brightness to the ball center and return float display RGB [0,1].

    Brightness is scaled so the mean luminance inside ``radius <= 0.10`` equals
    1.0 (saturated white core), then a mild display gamma (default 0.84) opens
    up rim chroma and soft shading without altering channel ratios.
    """
    arr = np.asarray(psf, dtype=np.float64)
    size = arr.shape[0]
    center = 0.5 * (size - 1)
    radius_px = 0.5 * size - 1.0
    yy, xx = np.mgrid[0:size, 0:size]
    rr = np.hypot(xx - center, yy - center) / radius_px
    core = rr <= center_radius
    luma = np.maximum(arr, 0.0) @ np.array([0.2126, 0.7152, 0.0722])
    center_level = float(luma[core].mean()) if np.any(core) else float(luma.max())
    if center_level <= 1e-12:
        center_level = max(float(luma.max()), 1e-12)
    disp = np.clip(np.maximum(arr, 0.0) / center_level, 0.0, 1.0)
    if gamma != 1.0:
        disp = np.power(disp, gamma)
    return disp


def _antialiased_display_psf(
    profile: Mapping[str, Any],
    sign_key: str,
    field: float,
    display_px: int,
    oversample: int = 2,
    blur_sigma_hi: float = 1.35,
) -> np.ndarray:
    """Bake at ``display_px * oversample``, low-pass slightly, normalize and
    downsample to ``display_px`` for a moire-free chart tile."""
    from PIL import Image

    hi = int(display_px * oversample)
    psf = bake_psf(profile, sign_key, field, aperture=None, size=hi, pupil_samples=int(hi * 1.55))
    for c in range(3):
        psf[..., c] = gaussian_filter(psf[..., c], sigma=blur_sigma_hi, mode="constant", cval=0.0)
    totals = psf.reshape(-1, 3).sum(axis=0)
    psf /= np.maximum(totals, 1e-12)[None, None, :]
    disp = psf_to_display_rgb(psf, gamma=0.84)
    rgb8 = (np.clip(disp, 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)
    tile = Image.fromarray(rgb8, mode="RGB").resize((display_px, display_px), Image.Resampling.LANCZOS)
    return np.asarray(tile, dtype=np.float64) / 255.0


def _draw_arrow_up(draw, x: float, y_top: float, y_bottom: float, color, width: int = 2):
    draw.line([(x, y_bottom), (x, y_top)], fill=color, width=width)
    draw.polygon([(x, y_top - 2), (x - 5, y_top + 6), (x + 5, y_top + 6)], fill=color)


def render_bokeh_chart(
    sign: int | str,
    output_path: str | Path | None = None,
    cell_px: int = 208,
    include_size_strip: bool = False,
) -> Path:
    """Render the 6 x 6 lens/field contact sheet for one defocus sign."""
    from PIL import Image, ImageDraw

    key = _sign_key(sign)
    out = Path(output_path) if output_path else CHART_DIR / f"{key}_bokeh_chart.png"
    out.parent.mkdir(parents=True, exist_ok=True)

    cols = len(FIELD_HEIGHTS)
    rows_n = len(LENS_ROSTER)
    label_w = 372
    pad = 30
    gap = 10
    head_h = 146
    row_gap = 12
    strip_h = 340 if include_size_strip else 0
    footer_h = 40

    grid_w = cols * cell_px + (cols - 1) * gap
    canvas_w = pad * 2 + label_w + grid_w
    grid_h = rows_n * cell_px + (rows_n - 1) * row_gap
    canvas_h = head_h + grid_h + (18 + strip_h if include_size_strip else 0) + footer_h + pad

    img = Image.new("RGB", (canvas_w, canvas_h), OBSIDIAN)
    draw = ImageDraw.Draw(img)

    f_title = _font(30, bold=True)
    f_sub = _font(14)
    f_col = _font(21, bold=True)
    f_col_sub = _font(12)
    f_lens = _font(21, bold=True)
    f_meta = _font(12, mono=True)
    f_sig = _font(13)
    f_small = _font(12)
    f_tiny = _font(11, mono=True)

    sign_label = "FRONT BOKEH  (CoC < 0)" if key == "front" else "REAR BOKEH  (CoC > 0)"
    title = f"CineGlass - Dual-Sign Chromatic RGB PSF  |  {sign_label}"
    draw.text((pad, 18), title, font=f_title, fill=OPTICAL_WHITE)
    sub = (
        "6 lenses x 6 radial field heights  |  R 656nm / G 587nm / B 486nm  |  "
        "per-channel energy sum = 1.0  |  brightness normalized to center  |  open stop"
    )
    draw.text((pad, 58), sub, font=f_sub, fill=SECONDARY)

    # Legend dots (R / G / B wavelengths)
    lx = pad
    ly = 90
    for c, (label, col) in enumerate(
        (("R 656 nm", (255, 72, 60)), ("G 587 nm", (84, 235, 120)), ("B 486 nm", (86, 132, 255)))
    ):
        cx = lx + c * 108
        draw.ellipse([cx, ly + 3, cx + 11, ly + 14], fill=col)
        draw.text((cx + 17, ly), label, font=f_tiny, fill=SECONDARY)

    # Orientation note
    note_x = pad + label_w + 250
    _draw_arrow_up(draw, note_x - 12, ly - 2, ly + 20, AMBER, 2)
    draw.text((note_x, ly), "TOP OF EACH BOKEH BALL = RADIALLY OUTWARD TOWARD FRAME EDGE", font=f_tiny, fill=AMBER)

    grid_x0 = pad + label_w
    header_y = 118
    for ci, h in enumerate(FIELD_HEIGHTS):
        cx = grid_x0 + ci * (cell_px + gap) + cell_px / 2.0
        pct = f"{int(round(h * 100))}%"
        tw = draw.textlength(pct, font=f_col)
        draw.text((cx - tw / 2.0, header_y), pct, font=f_col, fill=OPTICAL_WHITE if h > 0 else AMBER)
        label2 = ""
        if ci == 0:
            label2 = "on-axis"
        elif ci == 2:
            label2 = "field height"
        if label2:
            tw2 = draw.textlength(label2, font=f_col_sub)
            draw.text((cx - tw2 / 2.0, header_y + 26), label2, font=f_col_sub, fill=MUTED)

    # Separator line
    draw.line([(pad, 108), (canvas_w - pad, 108)], fill=PANEL_BORDER, width=1)

    tile_margin = max(8, int(round(cell_px * 0.075)))
    tile_px = cell_px - 2 * tile_margin
    _tile_cache: dict[tuple[str, str, float], np.ndarray] = {}

    def _tile(profile: Mapping[str, Any], sign_k: str, h: float) -> np.ndarray:
        cache_key = (profile["id"], sign_k, float(h))
        if cache_key not in _tile_cache:
            _tile_cache[cache_key] = _antialiased_display_psf(profile, sign_k, h, tile_px)
        return _tile_cache[cache_key]

    for ri, lens_id in enumerate(LENS_ROSTER):
        prof = load_lens(lens_id)
        y0 = head_h + ri * (cell_px + row_gap)

        # Row label block
        x_label = pad
        draw.text((x_label, y0 + 2), prof["displayName"], font=f_lens, fill=OPTICAL_WHITE)
        fmt = "Medium Format" if prof["format"] == "mediumFormat" else "Full Frame"
        meta = (
            f"{fmt} | {prof['equivalentFocalLength35mm']:.0f}mm f/{prof['equivalentMinAperture']:.1f} eq"
            f" | f/{prof['physicalMinAperture']:.1f} open"
        )
        draw.text((x_label, y0 + 31), meta, font=f_meta, fill=AMBER)
        opt = prof["opticalPSF"]
        sign_clip = opt["frontBaffleClip"] if key == "front" else opt["rearBaffleClip"]
        opt_line1 = (
            f"LoCA {opt['locaShiftDiopters']:.2f} D | latCA {opt['lateralCACornerPx']:.1f}px | clip {sign_clip:.2f}"
        )
        opt_line2 = (
            f"SA {opt['sphericalAberration']:.2f} | coma {opt['comaStrength']:.2f} | astig {opt['astigmatismRatio']:.2f}"
        )
        draw.text((x_label, y0 + 51), opt_line1, font=f_tiny, fill=SECONDARY)
        draw.text((x_label, y0 + 67), opt_line2, font=f_tiny, fill=MUTED)
        sig = "\n".join(textwrap.wrap(_SIGNATURE_TEXT[key][lens_id], width=48))
        draw.multiline_text((x_label, y0 + 92), sig, font=f_sig, fill=(196, 199, 208), spacing=4)

        # Cells
        for ci, h in enumerate(FIELD_HEIGHTS):
            x0 = grid_x0 + ci * (cell_px + gap)
            draw.rounded_rectangle(
                [x0, y0, x0 + cell_px - 1, y0 + cell_px - 1],
                radius=10,
                fill=CELL_BG,
                outline=PANEL_BORDER,
                width=1,
            )
            tile = _tile(prof, key, h)
            tile_img = Image.fromarray((np.clip(tile, 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8), mode="RGB")
            img.paste(tile_img, (x0 + tile_margin, y0 + tile_margin))

    # Bottom 1/40 physical size strip (rear chart only)
    if include_size_strip:
        strip_y = head_h + grid_h + 18
        draw.rounded_rectangle(
            [pad, strip_y, canvas_w - pad, strip_y + strip_h],
            radius=10,
            fill=PANEL,
            outline=PANEL_BORDER,
            width=1,
        )
        draw.text(
            (pad + 20, strip_y + 16),
            "STAGE 8  |  SIGNED CoC PHYSICAL CENTER BOKEH SIZE AT 1/40 MAGNIFICATION (BACKGROUND AT INFINITY)",
            font=_font(15, bold=True),
            fill=OPTICAL_WHITE,
        )
        draw.text(
            (pad + 20, strip_y + 41),
            "CoC_mm = (f_eq^2 / (N_eq (z_f - f_eq))) * (z - z_f)/z   ->   at m = 1/40: CoC_mm = entrance-pupil diameter / 40   |   ordered left to right: smallest -> largest",
            font=f_small,
            fill=SECONDARY,
        )
        table = center_bokeh_size_table(1.0 / 40.0)
        assert [r["id"] for r in table] == [
            "hc_50_f35",
            "leica_q_28_f17",
            "leica_q3_43_f2",
            "hc_80_f28",
            "hc_150_f32",
            "batis_85_f18",
        ], "1/40 center bokeh ordering drifted from the calibrated roster"
        max_d = max(r["centerBokehDiameterMM"] for r in table)
        max_disc = 172.0
        scale = max_disc / max_d
        slot_w = (canvas_w - 2 * pad - 36) / len(table)
        base_y = strip_y + strip_h - 128
        names = {
            "hc_50_f35": "HC 50",
            "leica_q_28_f17": "Q 28",
            "leica_q3_43_f2": "Q3 43",
            "hc_80_f28": "HC 80",
            "hc_150_f32": "HC 150",
            "batis_85_f18": "Batis 85",
        }
        for i, row in enumerate(table):
            prof = load_lens(row["id"])
            cx = pad + 18 + slot_w * (i + 0.5)
            disc = max(10, int(round(row["centerBokehDiameterMM"] * scale)))
            tile = _antialiased_display_psf(prof, "rear", 0.0, disc, oversample=2)
            tile_rgb8 = (np.clip(tile, 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)
            luma = np.clip(tile @ np.array([0.2126, 0.7152, 0.0722]), 0.0, 1.0)
            mask8 = (255.0 * np.clip(luma * 2.1 + 0.30 * (luma > 0.02), 0.0, 1.0)).astype(np.uint8)
            disc_img = Image.fromarray(tile_rgb8, mode="RGB")
            mask_img = Image.fromarray(mask8, mode="L")
            x_left = int(round(cx - disc / 2.0))
            y_top = int(round(base_y - disc))
            # Soft-alpha composite lights the disc onto the dark strip (no black box).
            img.paste(disc_img, (x_left, y_top), mask_img)

            # Baseline + diameter ruler
            half = max(disc, 44) / 2.0 + 8.0
            draw.line([(cx - half, base_y + 4), (cx + half, base_y + 4)], fill=PANEL_BORDER, width=2)
            tw = draw.textlength(names[row["id"]], font=_font(16, bold=True))
            draw.text((cx - tw / 2.0, base_y + 12), names[row["id"]], font=_font(16, bold=True), fill=OPTICAL_WHITE)
            line1 = f"f_eq {row['equivalentFocalLength35mm']:.0f}mm  f/{row['equivalentMinAperture']:.1f}"
            line2 = f"pupil {row['entrancePupilDiameterMM']:.2f} mm"
            line3 = f"CoC 1/40 = {row['centerBokehDiameterMM']:.3f} mm"
            line4 = f"{row['relativeToSmallest']:.2f}x  (rank {i + 1}/6)"
            for j, (line, font, colr) in enumerate(
                (
                    (line1, f_tiny, AMBER),
                    (line2, f_tiny, SECONDARY),
                    (line3, f_tiny, OPTICAL_WHITE),
                    (line4, f_tiny, SECONDARY),
                )
            ):
                tw2 = draw.textlength(line, font=font)
                draw.text((cx - tw2 / 2.0, base_y + 37 + j * 16), line, font=font, fill=colr)

        arrow_y = strip_y + strip_h - 16
        draw.line([(pad + 40, arrow_y), (canvas_w - pad - 40, arrow_y)], fill=PANEL_BORDER, width=1)
        draw.text((pad + 46, arrow_y - 15), "SMALLER ENTRANCE PUPIL / BOKEH", font=f_tiny, fill=MUTED)
        tw = draw.textlength("LARGER ENTRANCE PUPIL / BOKEH (Batis 85 > HC 150 > HC 80 > Q3 43 > Q 28 > HC 50)", font=f_tiny)
        draw.text((canvas_w - pad - 46 - tw, arrow_y - 15), "LARGER ENTRANCE PUPIL / BOKEH (Batis 85 > HC 150 > HC 80 > Q3 43 > Q 28 > HC 50)", font=f_tiny, fill=MUTED)

    footer = (
        "CineGlass golden reference  |  render_psf_chart.py  |  pupil overlap: shrinking iris inside fixed front/rear baffles  |  "
        "Seidel SA / coma / astigmatism + LoCA + lateral CA  |  strict sum(R)=sum(G)=sum(B)=1.0"
    )
    draw.text((pad, canvas_h - 24), footer, font=f_small, fill=MUTED)
    img.save(out, format="PNG", optimize=True)
    return out


def render_all_charts(chart_dir: str | Path | None = None, cell_px: int = 208) -> dict[str, Path]:
    base = Path(chart_dir) if chart_dir else CHART_DIR
    base.mkdir(parents=True, exist_ok=True)
    front = render_bokeh_chart("front", base / "front_bokeh_chart.png", cell_px=cell_px, include_size_strip=False)
    rear = render_bokeh_chart("rear", base / "rear_bokeh_chart.png", cell_px=cell_px, include_size_strip=True)
    return {"front": front, "rear": rear}


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Render CineGlass front/rear PSF bokeh contact sheets.")
    parser.add_argument("--out-dir", default=None)
    parser.add_argument("--cell", type=int, default=208)
    args = parser.parse_args(argv)
    paths = render_all_charts(args.out_dir, cell_px=args.cell)
    for key, path in paths.items():
        print(f"Wrote {key}: {path}")
    print("1/40 magnification center bokeh ordering:")
    for i, row in enumerate(center_bokeh_size_table()):
        print(
            f"  {i + 1}. {row['id']:<18} f_eq {row['equivalentFocalLength35mm']:>4.0f}mm  N_eq {row['equivalentMinAperture']:.1f}  "
            f"pupil {row['entrancePupilDiameterMM']:.3f} mm  CoC(1/40) {row['centerBokehDiameterMM']:.4f} mm  "
            f"({row['centerBokehDiameterMm'] if 'centerBokehDiameterMm' in row else row['centerBokehDiameterMM']:.4f})  x{row['relativeToSmallest']:.2f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
