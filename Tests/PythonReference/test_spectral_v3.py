"""Spectral Film Engine V3 (Stage 10A) NumPy reference mirror & parity tests.

Mirrors ``Sources/FilmEngine/SpectralV3/Shaders/SpectralFilmV3.metal`` and
``SpectralFilmV3Types.swift`` (uniform derivation, point transform, halation
passes, dye-cloud grain). The primary stock table below is asserted equal to
the explicit ``SpectralStockParams(...)`` literals in
``Sources/FilmEngine/SpectralV3/SpectralFilmV3Stocks.swift``.
"""

from __future__ import annotations

import json
import math
import re
from pathlib import Path

import numpy as np
import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
SPECTRAL_STOCKS_SWIFT = (
    REPO_ROOT / "Sources" / "FilmEngine" / "SpectralV3" / "SpectralFilmV3Stocks.swift"
)
FILM_STOCKS_DIR = REPO_ROOT / "Resources" / "FilmStocks"

LUMA_REC709 = np.array([0.2126, 0.7152, 0.0722], dtype=np.float64)
P3_TO_SRGB = np.array(
    [
        [1.22494018, -0.22494018, 0.0],
        [-0.04205695, 1.04205695, 0.0],
        [-0.01963755, -0.07863605, 1.09827360],
    ],
    dtype=np.float64,
)

# Zero-row-sum interlayer DIR coupler (R/G/B rows; diagonal -2c, neighbours +c).
_COUPLER_ROWS = ([-0.36, 0.18, 0.18], [0.18, -0.36, 0.18], [0.18, 0.18, -0.36])

PRIMARY_IDS = [
    "vision3_500t_2383",
    "vision3_250d_2383",
    "vision3_500t_3513",
    "archival_faded_print",
    "kodak_portra_400",
    "cinestill_800t",
    "kodak_trix_400",
]


def _stock(**overrides):
    base = dict(
        printStockName="Kodak 2383",
        monochrome=False,
        evOffset=0.0,
        channelCrosstalk=0.08,
        negativeGamma=0.62,
        negToeWidth=0.12,
        negToeKnee=-1.35,
        negShoulderKnee=1.30,
        negDMin=0.14,
        negDMax=2.55,
        negShoulderSoftness=1.0,
        couplerStrength=0.85,
        couplerRow0=list(_COUPLER_ROWS[0]),
        couplerRow1=list(_COUPLER_ROWS[1]),
        couplerRow2=list(_COUPLER_ROWS[2]),
        printFilterWarmth=-0.006,
        printFilterTint=0.0015,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.90,
        printMidTone=0.282,
        printDMin=0.045,
        printDMax=2.88,
        paperBlack=0.0,
        saturation=1.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.55,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.30, 0.07],
        grainSigma=0.021,
        grainScale=1.0,
        grainDyeCloudSize=1.6,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
    )
    base.update(overrides)
    return base


# Mirrors Sources/FilmEngine/SpectralV3/SpectralFilmV3Stocks.swift 1:1.
STOCKS = {
    # Vision3 500T is tungsten-balanced: its cool `inputBalanceRGB` gain cancels the CAT16 warm
    # bias of the shared V2 prepare step (D65 scene → 3200K balance) so 500T prints balanced
    # relative to daylight 250D instead of a heavy orange cast with warm-brown lifted shadows.
    "vision3_500t_2383": _stock(
        id="vision3_500t_2383",
        inputBalanceRGB=[0.742, 1.073, 1.529],
    ),
    "vision3_250d_2383": _stock(
        id="vision3_250d_2383",
        negativeGamma=0.61,
        negDMax=2.52,
        couplerStrength=0.80,
        halationStrength=0.42,
        halationTint=[1.0, 0.32, 0.09],
        grainSigma=0.018,
    ),
    "vision3_500t_3513": _stock(
        id="vision3_500t_3513",
        printStockName="Fuji 3513",
        negToeWidth=0.125,
        negDMax=2.56,
        printGamma=2.70,
        printMidTone=0.274,
        printDMin=0.050,
        printDMax=2.78,
        halationStrength=0.50,
        halationTint=[1.0, 0.30, 0.08],
        grainSigma=0.022,
        grainScale=1.05,
    ),
    "archival_faded_print": _stock(
        id="archival_faded_print",
        printStockName="Kodak 2383 (Faded)",
        channelCrosstalk=0.09,
        negativeGamma=0.60,
        negToeWidth=0.13,
        negToeKnee=-1.30,
        negShoulderKnee=1.28,
        negDMin=0.16,
        negDMax=2.50,
        negShoulderSoftness=1.05,
        couplerStrength=0.75,
        printGamma=2.05,
        printMidTone=0.319,
        printDMin=0.060,
        printDMax=2.24,
        saturation=0.82,
        fadeLift=0.14,
        halationStrength=0.38,
        halationTint=[1.0, 0.34, 0.12],
        grainSigma=0.023,
        grainScale=1.1,
        grainDyeCloudSize=1.7,
        highlightDesatStart=0.54,
        highlightDesatStrength=0.46,
        whitePoint=0.96,
    ),
    "kodak_portra_400": _stock(
        id="kodak_portra_400",
        channelCrosstalk=0.07,
        negativeGamma=0.56,
        negToeWidth=0.14,
        negToeKnee=-1.40,
        negShoulderKnee=1.35,
        negDMin=0.16,
        negDMax=2.40,
        couplerStrength=0.62,
        printGamma=2.66,
        printMidTone=0.264,
        printDMin=0.048,
        printDMax=2.86,
        saturation=0.96,
        halationStrength=0.28,
        halationRadiusWide=0.012,
        halationRadiusCore=0.0042,
        halationTint=[1.0, 0.32, 0.10],
        grainSigma=0.018,
        grainScale=0.85,
        grainDyeCloudSize=1.5,
        highlightDesatStart=0.60,
        highlightDesatStrength=0.40,
    ),
    "cinestill_800t": _stock(
        id="cinestill_800t",
        channelCrosstalk=0.09,
        negativeGamma=0.64,
        negDMin=0.15,
        negDMax=2.58,
        couplerStrength=0.90,
        printGamma=2.65,
        printMidTone=0.286,
        printDMin=0.050,
        printDMax=2.76,
        saturation=1.04,
        halationStrength=0.62,
        halationRadiusWide=0.016,
        halationRadiusCore=0.0056,
        halationTint=[1.0, 0.28, 0.06],
        grainSigma=0.026,
        grainScale=1.15,
        grainDyeCloudSize=1.8,
    ),
    "kodak_trix_400": _stock(
        id="kodak_trix_400",
        printStockName="Kodak 2383 (B&W Print)",
        monochrome=True,
        channelCrosstalk=0.0,
        negativeGamma=0.72,
        negToeWidth=0.14,
        negDMin=0.22,
        negDMax=2.65,
        couplerStrength=0.0,
        couplerRow0=[0.0, 0.0, 0.0],
        couplerRow1=[0.0, 0.0, 0.0],
        couplerRow2=[0.0, 0.0, 0.0],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        printGamma=2.80,
        printMidTone=0.237,
        printDMin=0.040,
        printDMax=2.90,
        saturation=0.0,
        halationStrength=0.12,
        halationRadiusWide=0.010,
        halationRadiusCore=0.0035,
        halationTint=[1.0, 0.72, 0.50],
        grainSigma=0.034,
        grainScale=1.25,
        grainDyeCloudSize=2.0,
        highlightDesatStart=0.60,
        highlightDesatStrength=0.35,
        whitePoint=0.97,
    ),
}


# ---------------------------------------------------------------------------
# Swift literal parser (stock coverage + parity)
# ---------------------------------------------------------------------------


def _split_top_level(body: str) -> list[str]:
    items: list[str] = []
    depth = 0
    in_string = False
    current: list[str] = []
    for ch in body:
        if ch == '"':
            in_string = not in_string
            current.append(ch)
        elif in_string:
            current.append(ch)
        elif ch == "[":
            depth += 1
            current.append(ch)
        elif ch == "]":
            depth -= 1
            current.append(ch)
        elif ch == "," and depth == 0:
            items.append("".join(current).strip())
            current = []
        else:
            current.append(ch)
    tail = "".join(current).strip()
    if tail:
        items.append(tail)
    return items


def _parse_swift_value(raw: str):
    raw = raw.strip()
    if raw.startswith('"') and raw.endswith('"'):
        return raw[1:-1]
    if raw == "true":
        return True
    if raw == "false":
        return False
    if raw.startswith("[") and raw.endswith("]"):
        inner = raw[1:-1].strip()
        if not inner:
            return []
        return [float(piece.strip()) for piece in inner.split(",")]
    return float(raw)


def parse_swift_stocks(path: Path = SPECTRAL_STOCKS_SWIFT) -> dict[str, dict]:
    text = path.read_text(encoding="utf-8")
    parsed: dict[str, dict] = {}
    token = "SpectralStockParams("
    index = 0
    while True:
        start = text.find(token, index)
        if start < 0:
            break
        # Ignore mentions inside comments/doc strings: only parse call sites at line start.
        line_start = text.rfind("\n", 0, start) + 1
        if text[line_start:start].strip():
            index = start + len(token)
            continue
        depth = 0
        cursor = start + len(token) - 1
        while cursor < len(text):
            if text[cursor] == "(":
                depth += 1
            elif text[cursor] == ")":
                depth -= 1
                if depth == 0:
                    break
            cursor += 1
        if cursor >= len(text):
            break
        body = text[start + len(token):cursor]
        params: dict = {}
        for item in _split_top_level(body):
            key, sep, value = item.partition(":")
            if not sep:
                continue
            params[key.strip()] = _parse_swift_value(value)
        if "id" in params:
            parsed[params["id"]] = params
        index = cursor + 1
    return parsed


# ---------------------------------------------------------------------------
# NumPy mirror of SpectralFilmV3.metal
# ---------------------------------------------------------------------------


def sanitize(values):
    arr = np.asarray(values, dtype=np.float64)
    out = np.where(np.isnan(arr), 0.0, arr)
    out = np.where(np.isposinf(out), 65504.0, out)
    out = np.where(np.isneginf(out), 0.0, out)
    return np.clip(out, -65504.0, 65504.0)


def luma(rgb):
    return np.asarray(rgb, dtype=np.float64) @ LUMA_REC709


def smoothstep(edge0: float, edge1: float, x):
    t = np.clip((np.asarray(x, dtype=np.float64) - edge0) / max(edge1 - edge0, 1e-6), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def softplus_log10(x):
    t = np.clip(np.asarray(x, dtype=np.float64), -60.0, 60.0)
    hi_mask = t > 12.0
    low_safe = np.where(hi_mask, 0.0, t)
    lo_val = np.log10(1.0 + 10.0 ** low_safe)
    hi_val = t + np.log10(1.0 + 10.0 ** (-np.where(hi_mask, t, 12.0)))
    return np.where(hi_mask, hi_val, lo_val)


def make_uniforms(
    params: dict,
    width: int,
    height: int,
    seed: int = 0,
    grain_enabled: bool = True,
    ev_offset: float = 0.0,
    filter_warmth: float = 0.0,
    filter_tint: float = 0.0,
    halation_strength: float | None = None,
    grain_scale: float | None = None,
    saturation: float | None = None,
) -> dict:
    safe_w = max(int(width), 1)
    safe_h = max(int(height), 1)
    flags = (1 if params["monochrome"] else 0) | (2 if grain_enabled else 0)
    wide_sigma = max(params["halationRadiusWide"] * safe_w, 0.35)
    core_sigma = max(params["halationRadiusCore"] * safe_w, 0.25)

    def row(values, w=0.0):
        padded = list(values) + [0.0, 0.0, 0.0]
        return [float(padded[0]), float(padded[1]), float(padded[2]), float(w)]

    h_strength = params["halationStrength"] if halation_strength is None else halation_strength
    g_scale = params["grainScale"] if grain_scale is None else grain_scale
    sat = params["saturation"] if saturation is None else saturation
    balance = list(params.get("inputBalanceRGB", [1.0, 1.0, 1.0]))
    while len(balance) < 3:
        balance.append(1.0)
    balance_gain = [
        min(max(float(balance[i]), 0.05), 8.0) if math.isfinite(float(balance[i])) else 1.0
        for i in range(3)
    ]
    ev = ev_offset if math.isfinite(ev_offset) else 0.0
    stock_warmth = float(params["printFilterWarmth"])
    stock_tint = float(params["printFilterTint"])
    warmth = (filter_warmth if math.isfinite(filter_warmth) else 0.0) + (
        stock_warmth if math.isfinite(stock_warmth) else 0.0
    )
    tint = (filter_tint if math.isfinite(filter_tint) else 0.0) + (
        stock_tint if math.isfinite(stock_tint) else 0.0
    )
    return {
        "dimensions": [safe_w, safe_h, int(seed) & 0xFFFFFFFF, flags],
        "exposure": [min(max(ev, -8.0), 8.0), min(max(params["channelCrosstalk"], 0.0), 1.0), math.log10(0.18), 0.0],
        "negCurve": [
            max(params["negativeGamma"], 0.001),
            max(params["negToeWidth"], 0.02),
            params["negToeKnee"],
            params["negShoulderKnee"],
        ],
        "negRange": [
            params["negDMin"],
            max(params["negDMax"], params["negDMin"] + 1e-4),
            max(params["negShoulderSoftness"], 0.05),
            0.0,
        ],
        "couplerRow0": row(params["couplerRow0"], max(params["couplerStrength"], 0.0)),
        "couplerRow1": row(params["couplerRow1"]),
        "couplerRow2": row(params["couplerRow2"]),
        "printTone": [
            warmth,
            tint,
            max(params["printGamma"], 0.1),
            min(max(params["printMidTone"], 0.01), 0.99),
        ],
        "printRange": [
            params["printDMin"],
            max(params["printDMax"], params["printDMin"] + 1e-4),
            max(params["paperBlack"], 0.0),
            max(params["fadeLift"], 0.0),
        ],
        "printLook": [max(sat, 0.0), balance_gain[0], balance_gain[1], balance_gain[2]],
        "halation": [params["halationThreshold"], max(h_strength, 0.0), wide_sigma, core_sigma],
        "halationTint": list(params["halationTint"][:3]) + [0.0],
        "grain": [max(params["grainSigma"], 0.0), max(g_scale, 0.0), max(params["grainDyeCloudSize"], 1.0), 0.0],
        "display": [
            min(max(params["highlightDesatStart"], 0.0), 0.999),
            min(max(params["highlightDesatStrength"], 0.0), 1.0),
            max(params["whitePoint"], 0.1),
            0.0,
        ],
    }


def neg_density(x, u):
    gamma = max(u["negCurve"][0], 1e-3)
    w = max(u["negCurve"][1], 0.02)
    x_toe = u["negCurve"][2]
    x_shoulder = u["negCurve"][3]
    d_min = u["negRange"][0]
    d_max = max(u["negRange"][1], d_min + 1e-4)
    soft = max(u["negRange"][2], 0.05)
    d_toe = d_min + gamma * w * softplus_log10((x - x_toe) / w)
    d_start = d_min + gamma * w * float(softplus_log10((x_shoulder - x_toe) / w))
    span = max(d_max - d_start, 1e-4)
    d_shoulder = d_start + span * np.tanh(np.maximum(d_toe - d_start, 0.0) / (span * soft))
    return np.where(d_toe > d_start, d_shoulder, d_toe)


def print_density(density_delta, u):
    d_min = u["printRange"][0]
    d_max = max(u["printRange"][1], d_min + 1e-4)
    delta = d_max - d_min
    gamma = max(u["printTone"][2], 0.1)
    frac = min(max(u["printTone"][3], 0.01), 0.99)
    mid_logit = math.log(frac / (1.0 - frac))
    k = 4.0 * gamma / delta
    arg = np.clip(mid_logit - k * np.asarray(density_delta, dtype=np.float64), -60.0, 60.0)
    return d_min + delta / (1.0 + np.exp(-arg))


def point_transform_uniform(rgb, u):
    scene = np.maximum(np.asarray(rgb, dtype=np.float64), 0.0)
    scene = sanitize(scene)
    # Film balance gain (tungsten-balance compensation) applied before log exposure.
    gain = np.clip(sanitize(np.asarray(u["printLook"][1:4], dtype=np.float64)), 0.05, 8.0)
    scene = scene * gain
    mono = (u["dimensions"][3] & 1) != 0
    ev = min(max(u["exposure"][0], -8.0), 8.0)
    exposed_linear = scene * (2.0 ** ev)
    scene_luma = luma(exposed_linear)
    if mono:
        exposed = np.repeat(scene_luma[..., None], 3, axis=-1)
    else:
        crosstalk = min(max(u["exposure"][1], 0.0), 1.0)
        exposed = exposed_linear * (1.0 - crosstalk) + scene_luma[..., None] * crosstalk
    log_e = np.log10(np.clip(exposed, 1e-6, 1e6))
    x = log_e - u["exposure"][2] - u["exposure"][3]
    density = neg_density(x, u)
    strength = max(u["couplerRow0"][3], 0.0)
    if (not mono) and strength > 0.0:
        rel = np.maximum(density - u["negRange"][0], 0.0)
        inhibition = np.stack(
            [
                rel @ np.asarray(u["couplerRow0"][:3]),
                rel @ np.asarray(u["couplerRow1"][:3]),
                rel @ np.asarray(u["couplerRow2"][:3]),
            ],
            axis=-1,
        )
        density = np.clip(density - strength * inhibition, u["negRange"][0], u["negRange"][1])
    d_ref = float(neg_density(np.zeros(3), u)[0])
    delta = density - d_ref
    if not mono:
        filt = np.array([0.0, -u["printTone"][1], -u["printTone"][0]], dtype=np.float64)
        delta = delta - filt
    d_print = print_density(delta, u)
    fade = max(u["printRange"][3], 0.0)
    floor = u["printRange"][0] + max(u["printRange"][2], 0.0)
    d_print = np.maximum(d_print - fade, floor)
    transmittance = np.clip(10.0 ** (-(d_print - u["printRange"][0])), 0.0, 1.0)
    if mono:
        transmittance = np.repeat(transmittance[..., :1], 3, axis=-1)
    else:
        sat = max(u["printLook"][0], 0.0)
        y_t = luma(transmittance)[..., None]
        transmittance = np.clip(y_t + (transmittance - y_t) * sat, 0.0, 1.0)
    linear = transmittance @ P3_TO_SRGB.T
    linear = np.maximum(linear, 0.0)
    y = np.maximum(luma(linear), 0.0)
    roll = smoothstep(min(max(u["display"][0], 0.0), 0.999), 1.0, y)
    desat = roll * min(max(u["display"][1], 0.0), 1.0)
    linear = linear + (y[..., None] - linear) * desat[..., None]
    linear = linear * max(u["display"][2], 0.0)
    if mono:
        linear = np.repeat(luma(linear)[..., None], 3, axis=-1)
    return np.clip(sanitize(linear), 0.0, 1.0)


# D65 reference scene chromaticity for a white-balanced camera frame (the shared CAT16 prepare
# step's gray-world illuminant estimate) and the typical mid-grey adapting luminance used by
# `LabTimingEngine.adaptationDegree`.
D65_SCENE_XY = (0.3127, 0.3290)
REFERENCE_ADAPTING_LUMINANCE = 18.0


def cat16_balance_input(stock_id: str, rgb) -> np.ndarray:
    """Applies the shared Film V2 CAT16 prepare balance (scene D65 → stock `balanceKelvin`)
    exactly like `LabTimingEngine.cat16Params` / `FilmPipeline.preparePhase`."""
    import ref_film_v2 as film_ref

    path = FILM_STOCKS_DIR / f"{stock_id}.json"
    if not path.exists():
        path = FILM_STOCKS_DIR / "catalog" / f"{stock_id}.json"
    stock = json.loads(path.read_text(encoding="utf-8"))
    matrix, _ = film_ref.cat16_matrix(
        D65_SCENE_XY,
        float(stock["balanceKelvin"]),
        float(stock["cat16DegreeFactor"]),
        REFERENCE_ADAPTING_LUMINANCE,
    )
    return np.asarray(rgb, dtype=np.float64) @ matrix.T


def pipeline_input(stock_id: str, rgb) -> np.ndarray:
    """Real pipeline input to the V3 point transform: stocks with a tungsten-balance gain are
    evaluated after the shared CAT16 prepare balance (the warm bias that gain compensates)."""
    if STOCKS[stock_id]["inputBalanceRGB"] != [1.0, 1.0, 1.0]:
        return cat16_balance_input(stock_id, rgb)
    return np.asarray(rgb, dtype=np.float64)


def point_transform(params: dict, rgb, width: int = 64, ev_offset: float = 0.0,
                    filter_warmth: float = 0.0, filter_tint: float = 0.0):
    u = make_uniforms(
        params,
        width,
        max(int(np.asarray(rgb).size / 3 / max(width, 1)), 1),
        ev_offset=ev_offset,
        filter_warmth=filter_warmth,
        filter_tint=filter_tint,
    )
    return point_transform_uniform(rgb, u)


def srgb_oetf(x):
    c = np.clip(np.asarray(x, dtype=np.float64), 0.0, 1.0)
    return np.where(c <= 0.0031308, 12.92 * c, 1.055 * (c ** (1.0 / 2.4)) - 0.055)


def gaussian_blur_axis(image: np.ndarray, sigma: float, axis: int) -> np.ndarray:
    s = max(float(sigma), 0.1)
    radius = max(1, min(192, int(math.ceil(3.0 * s))))
    length = image.shape[axis]
    coords = np.arange(length)
    total = np.zeros_like(image, dtype=np.float64)
    weight_sum = 0.0
    for k in range(-radius, radius + 1):
        weight = math.exp(-0.5 * (float(k) / s) ** 2)
        weight_sum += weight
        idx = np.clip(coords + k, 0, length - 1)
        total += weight * np.take(image, idx, axis=axis)
    return total / max(weight_sum, 1e-6)


def halation_composite(scene_rgb, params: dict, width: int, strength: float | None = None):
    scene = np.maximum(sanitize(scene_rgb), 0.0)
    h_strength = params["halationStrength"] if strength is None else strength
    if h_strength <= 0.0:
        return scene
    excess = np.maximum(luma(scene) - params["halationThreshold"], 0.0)
    wide_sigma = max(params["halationRadiusWide"] * float(width), 0.35)
    core_sigma = max(params["halationRadiusCore"] * float(width), 0.25)
    wide = gaussian_blur_axis(gaussian_blur_axis(excess, wide_sigma, 1), wide_sigma, 0)
    core = gaussian_blur_axis(gaussian_blur_axis(excess, core_sigma, 1), core_sigma, 0)
    halo = 0.70 * wide + 0.30 * core
    tint = np.maximum(np.asarray(params["halationTint"][:3], dtype=np.float64), 0.0)
    out = scene + (h_strength * np.maximum(halo, 0.0))[..., None] * tint
    return np.clip(sanitize(out), 0.0, 65504.0)


def pcg_hash(value):
    mask = np.uint64(0xFFFFFFFF)
    v = np.asarray(value, dtype=np.uint64) & mask
    state = (v * np.uint64(747796405) + np.uint64(2891336453)) & mask
    shift = ((state >> np.uint64(28)) + np.uint64(4)) & mask
    word = (((state >> shift) ^ state) * np.uint64(277803737)) & mask
    return ((word >> np.uint64(22)) ^ word) & mask


def unit_from_hash(h):
    return (np.floor(np.asarray(h, dtype=np.float64) / 256.0) + 0.5) * (1.0 / 16777216.0)


def gaussian_hash(seed: int, x, y, channel: int):
    mask = np.uint64(0xFFFFFFFF)
    xx = np.asarray(x, dtype=np.uint64) & mask
    yy = np.asarray(y, dtype=np.uint64) & mask
    base = (
        np.uint64(seed)
        ^ ((xx * np.uint64(0x9E3779B9)) & mask)
        ^ ((yy * np.uint64(0x85EBCA6B)) & mask)
        ^ ((np.uint64(channel) * np.uint64(0xC2B2AE35)) & mask)
    ) & mask
    h1 = pcg_hash(base ^ np.uint64(0xA511E9B3))
    h2 = pcg_hash(base ^ np.uint64(0x63D83595))
    u1 = unit_from_hash(h1)
    u2 = unit_from_hash(h2)
    return np.sqrt(-2.0 * np.log(np.maximum(u1, 1e-7))) * np.cos(2.0 * math.pi * u2)


def cloud_noise(seed: int, fx, fy, channel: int):
    ix = np.floor(fx)
    iy = np.floor(fy)
    tx = fx - ix
    ty = fy - iy
    sx = tx * tx * (3.0 - 2.0 * tx)
    sy = ty * ty * (3.0 - 2.0 * ty)
    x0 = np.maximum(ix, 0.0).astype(np.int64)
    y0 = np.maximum(iy, 0.0).astype(np.int64)
    n00 = gaussian_hash(seed, x0, y0, channel)
    n10 = gaussian_hash(seed, x0 + 1, y0, channel)
    n01 = gaussian_hash(seed, x0, y0 + 1, channel)
    n11 = gaussian_hash(seed, x0 + 1, y0 + 1, channel)
    wx0 = 1.0 - sx
    wx1 = sx
    wy0 = 1.0 - sy
    wy1 = sy
    nx0 = n00 * wx0 + n10 * wx1
    nx1 = n01 * wx0 + n11 * wx1
    value = nx0 * wy0 + nx1 * wy1
    # Variance-preserving normalization keeps unit-variance grain under bilinear interpolation
    # (12 MP gauge = 1:1; 48 MP gauge = 2 px cells with no contrast washout).
    norm = np.sqrt((wx0 * wx0 + wx1 * wx1) * (wy0 * wy0 + wy1 * wy1))
    return value / np.maximum(norm, 1e-6)


def grain_encode_uniform(linear_rgb: np.ndarray, u: dict) -> np.ndarray:
    height, width, _ = linear_rgb.shape
    linear = np.clip(sanitize(linear_rgb), 0.0, 1.0)
    mono = (u["dimensions"][3] & 1) != 0
    grain_on = (u["dimensions"][3] & 2) != 0
    if grain_on and u["grain"][0] > 0.0 and u["grain"][1] > 0.0:
        seed = u["dimensions"][2]
        xs = np.arange(width, dtype=np.uint64)[None, :]
        ys = np.arange(height, dtype=np.uint64)[:, None]
        lum = luma(linear)
        gate = smoothstep(0.0015, 0.035, lum) * (1.0 - smoothstep(0.82, 1.0, lum))
        sigma = (u["grain"][0] * u["grain"][1] * gate)[..., None]
        gauge = max(max(width, height) / 4032.0, 1.0)
        cell = max(u["grain"][2], 1.0) * gauge
        px = xs.astype(np.float64)
        py = ys.astype(np.float64)
        fx = px / gauge
        fy = py / gauge
        cx = px / cell
        cy = py / cell

        def channel_noise(channel: int):
            fine = cloud_noise(seed, fx, fy, channel)
            clump = cloud_noise(seed, cx, cy, channel)
            return 0.60 * fine + 0.40 * clump

        if mono:
            noise = np.repeat(channel_noise(0)[..., None], 3, axis=-1)
        else:
            noise = np.stack([channel_noise(c) for c in range(3)], axis=-1)
        linear = np.clip(linear + noise * sigma, 0.0, 1.0)
        if mono:
            linear = np.repeat(luma(linear)[..., None], 3, axis=-1)
    return np.clip(sanitize(srgb_oetf(linear)), 0.0, 1.0)


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------


def test_stock_coverage_matches_swift():
    parsed = parse_swift_stocks()
    assert set(parsed) == set(STOCKS)
    assert [s["id"] for s in parsed.values()]  # non-empty explicit table
    assert set(PRIMARY_IDS).issubset(parsed)
    assert parsed["kodak_trix_400"]["monochrome"] is True
    assert parsed["archival_faded_print"]["fadeLift"] == pytest.approx(0.14)

    for stock_id, expected in STOCKS.items():
        actual = parsed[stock_id]
        assert set(actual) == set(expected), f"key mismatch for {stock_id}"
        for key, value in expected.items():
            if isinstance(value, str):
                assert actual[key] == value
            elif isinstance(value, bool):
                assert actual[key] is value
            elif isinstance(value, list):
                assert len(actual[key]) == len(value)
                for a, b in zip(actual[key], value):
                    assert a == pytest.approx(b, abs=1e-9)
            else:
                assert actual[key] == pytest.approx(value, abs=1e-9)

    # Every explicit stock maps to a real catalog JSON stock id.
    catalog_ids = {p.stem for p in list(FILM_STOCKS_DIR.glob("*.json")) + list((FILM_STOCKS_DIR / "catalog").glob("*.json"))}
    assert len(catalog_ids) == 23
    assert set(STOCKS).issubset(catalog_ids)


@pytest.mark.parametrize("stock_id", PRIMARY_IDS)
def test_neutral_ramp_monotonic(stock_id):
    params = STOCKS[stock_id]
    ramp = np.geomspace(0.001, 16.0, 64)
    rgb = np.repeat(ramp[:, None], 3, axis=1)
    out = point_transform(params, rgb, width=64)
    assert np.all(np.isfinite(out))
    lums = luma(out)
    diffs = np.diff(lums)
    assert np.min(diffs) >= -1e-5, f"{stock_id} non-monotonic: {np.min(diffs)}"
    assert lums[-1] > lums[0] + 0.9
    assert lums[0] < 0.02, f"lifted black floor for {stock_id}: {lums[0]}"
    assert lums[-1] > 0.8


@pytest.mark.parametrize("stock_id", PRIMARY_IDS)
def test_neutral_grey_balance(stock_id):
    params = STOCKS[stock_id]
    stops = np.array([0.05, 0.18, 0.5, 1.0, 4.0])
    rgb = np.repeat(stops[:, None], 3, axis=1)
    # Stocks with a tungsten-balance gain (500T) are checked on the real pipeline path after the
    # shared CAT16 prepare balance; unit-gain stocks stay on the direct neutral point transform.
    out = point_transform(params, pipeline_input(stock_id, rgb), width=8)
    for index, level in enumerate(stops):
        channels = out[index]
        assert np.all(np.isfinite(channels))
        spread = float(channels.max() - channels.min())
        if params["monochrome"]:
            assert spread < 2e-4, f"cast at {level} for {stock_id}: {channels}"
        else:
            # Tiny intentional warm-neutral enlarger trim: blue sits slightly below
            # red/green (no cool-magenta lift) while green trims the rosy cast, staying
            # far cleaner than V2's heavy yellow-olive balance.
            assert spread < 0.015, f"neutral cast too large at {level} for {stock_id}: {channels}"
            assert channels[2] <= min(channels[0], channels[1]) + 2e-4, (
                f"cool/blue lift at {level} for {stock_id}: {channels}"
            )
            ratio = float(channels.max() / max(channels.min(), 1e-6))
            assert ratio < 1.06, f"heavy olive/magenta cast at {level} for {stock_id}: {channels}"
    mid = luma(out[1])
    assert 0.13 < mid < 0.29, f"unexpected mid-grey for {stock_id}: {mid}"
    if not params["monochrome"]:
        mid_srgb = float(srgb_oetf(mid))
        assert 0.38 < mid_srgb < 0.62


def test_500t_tungsten_balance_relative_to_250d():
    """Vision3 500T (tungsten-balanced) must print balanced relative to daylight 250D after the
    shared CAT16 prepare step — not the pre-fix heavy orange cast with warm-brown lifted shadows."""
    t_params = STOCKS["vision3_500t_2383"]
    d_params = STOCKS["vision3_250d_2383"]
    # The compensation is a real cool gain (blue > green > red) that cancels the CAT16 warm bias.
    gain = t_params["inputBalanceRGB"]
    assert gain[2] > gain[1] > gain[0] > 0.0
    assert 0.6 < gain[0] < 1.0 and 1.0 < gain[1] < 1.2 and 1.3 < gain[2] < 1.8

    mid = np.array([[0.18, 0.18, 0.18]])
    t_mid = point_transform(t_params, cat16_balance_input("vision3_500t_2383", mid), width=4)[0]
    d_mid = point_transform(d_params, cat16_balance_input("vision3_250d_2383", mid), width=4)[0]
    t_chroma = float(t_mid.max() - t_mid.min())
    d_chroma = float(d_mid.max() - d_mid.min())
    t_ratio = float(t_mid[0] / max(t_mid[2], 1e-6))
    d_ratio = float(d_mid[0] / max(d_mid[2], 1e-6))
    # 500T prints balanced (tiny warm-neutral trim) instead of a saturated orange cast...
    assert t_chroma < 0.02, f"500T still warm/orange at mid-grey: {t_mid}"
    assert 0.9 < t_ratio < 1.2, f"500T mid-grey not tungsten-balanced: {t_mid}"
    # ...while daylight 250D keeps its mild warm bias → 500T is the cooler tungsten balance.
    assert d_ratio > 1.3 and d_chroma > 0.03, f"250D daylight warm bias missing: {d_mid}"
    assert t_ratio < d_ratio

    # Deep shadows stay dense neutral 2383 black (no warm-brown lifted haze).
    lows = np.repeat(np.array([0.0, 0.002, 0.05])[:, None], 3, axis=1)
    t_low = point_transform(t_params, cat16_balance_input("vision3_500t_2383", lows), width=8)
    t_luma = luma(t_low)
    assert float(t_luma[1]) < 0.004, f"500T deep shadow lifted: {t_low[1]}"
    assert float(t_low[1].max() - t_low[1].min()) < 0.002, f"500T warm-brown shadow cast: {t_low[1]}"
    assert float(t_luma[2]) < 0.022, f"500T shadow haze at 0.05: {t_low[2]}"
    assert float(t_low[2].max() - t_low[2].min()) < 0.01

    # Pre-fix regression: without the balance gain the same 500T input was a heavy orange cast.
    no_gain = dict(t_params, inputBalanceRGB=[1.0, 1.0, 1.0])
    warm_mid = point_transform(no_gain, cat16_balance_input("vision3_500t_2383", mid), width=4)[0]
    assert float(warm_mid.max() - warm_mid.min()) > 0.15


def test_mid_grey_anchor_open():
    anchors = {
        "vision3_500t_2383": 0.156,
        "vision3_250d_2383": 0.156,
        "vision3_500t_3513": 0.176,
        "archival_faded_print": 0.268,
        "kodak_portra_400": 0.178,
        "cinestill_800t": 0.165,
        "kodak_trix_400": 0.204,
    }
    for stock_id, anchor in anchors.items():
        out = point_transform(
            STOCKS[stock_id],
            pipeline_input(stock_id, np.array([[0.18, 0.18, 0.18]])),
            width=4,
        )
        mid = float(luma(out[0]))
        assert 0.14 < mid < 0.285, f"mid-grey collapsed/blew out for {stock_id}: {mid}"
        assert abs(mid - anchor) < 0.006, f"mid-grey drifted for {stock_id}: {mid} vs {anchor}"


def test_deep_shadow_dmax_bound():
    lows = np.repeat(np.array([0.0, 0.0005, 0.001, 0.0019, 0.002])[:, None], 3, axis=1)
    black_floor = {}
    for stock_id in PRIMARY_IDS:
        out = point_transform(STOCKS[stock_id], lows, width=8)
        assert np.all(np.isfinite(out))
        lums = luma(out)
        # Deep shadows settle into a smooth, dense print plateau without ringing.
        assert float(np.max(np.abs(np.diff(lums)))) < 5e-4, f"deep shadow step for {stock_id}: {lums}"
        black = float(lums[-1])
        black_floor[stock_id] = black
        if stock_id == "archival_faded_print":
            assert 0.010 < black < 0.022, f"faded print toe must stay lifted: {black}"
        else:
            assert 0.001 < black < 0.0042, f"deep shadow D-max out of bounds for {stock_id}: {black}"
    # Clean theatrical/print stocks sit far below the pre-calibration floor
    # (previously ~0.0057 linear for 2383, ~0.0082 for 3513, ~0.0097 for Portra).
    assert black_floor["vision3_500t_2383"] < 0.0030
    for stock_id in (
        "vision3_500t_2383",
        "vision3_250d_2383",
        "vision3_500t_3513",
        "kodak_portra_400",
        "cinestill_800t",
        "kodak_trix_400",
    ):
        assert black_floor[stock_id] < 0.0040
    # Faded print stays clearly distinct from clean 2383 theatrical prints.
    assert black_floor["archival_faded_print"] > black_floor["vision3_500t_2383"] * 3.0


def test_print_contrast_snap():
    # Output(0.18)/output(0.05) rises sharply versus the old flat print curve while
    # keeping the 0.18 mid-grey anchor open (tested separately above).
    min_snap = {
        "vision3_500t_2383": 7.5,
        "vision3_250d_2383": 7.5,
        "vision3_500t_3513": 6.5,
        "kodak_portra_400": 5.0,
        "cinestill_800t": 6.5,
        "kodak_trix_400": 8.0,
    }
    stops = np.array([[0.05] * 3, [0.18] * 3])
    snaps = {}
    for stock_id in PRIMARY_IDS:
        out = point_transform(STOCKS[stock_id], stops, width=4)
        lums = luma(out)
        snaps[stock_id] = float(lums[1] / max(lums[0], 1e-9))
        if stock_id in min_snap:
            assert snaps[stock_id] > min_snap[stock_id], (
                f"low print contrast snap for {stock_id}: {snaps[stock_id]}"
            )
    # Intentionally lifted faded stock stays far flatter than clean 2383.
    assert snaps["archival_faded_print"] > 4.0
    assert snaps["archival_faded_print"] < snaps["vision3_500t_2383"] * 0.65


def test_highlight_saturation_rolloff():
    params = STOCKS["vision3_500t_2383"]
    base = np.array([1.0, 0.15, 0.10])
    scales = [0.25, 0.5, 1.0, 2.0, 4.0, 8.0]
    rgb = np.stack([base * s for s in scales])
    out = point_transform(params, rgb, width=8)
    chroma = out.max(axis=1) - out.min(axis=1)
    lums = luma(out)
    assert np.all(np.isfinite(out))
    # Red stays the dominant channel (no hue inversion) and luma rises monotonically.
    assert np.all(out[:, 0] >= out[:, 1] - 1e-4)
    assert np.all(out[:, 0] >= out[:, 2] - 1e-4)
    assert np.all(np.diff(lums) >= -1e-5)
    # Chroma rolls off smoothly in highlights instead of clipping/twisting.
    peak = int(np.argmax(chroma))
    assert peak >= 2
    assert chroma[-1] < chroma[peak] * 0.6
    tail_diffs = np.diff(chroma[peak:])
    assert np.all(tail_diffs <= 1e-4)
    # Chroma direction (hue) stays consistent between midtone and highlight.
    mid_vec = out[peak - 1] - lums[peak - 1]
    high_vec = out[-1] - lums[-1]
    cos = float(mid_vec @ high_vec / (np.linalg.norm(mid_vec) * np.linalg.norm(high_vec) + 1e-12))
    assert cos > 0.9, f"hue drift too large: cos={cos}"


def test_dir_coupler_separation_vs_zero():
    # Unit-gain daylight stock so the zero-row-sum neutral invariant holds on a neutral input.
    params = STOCKS["vision3_250d_2383"]
    no_coupler = dict(params, couplerStrength=0.0)
    patches = np.array(
        [
            [0.60, 0.12, 0.08],
            [0.10, 0.55, 0.12],
            [0.08, 0.14, 0.60],
        ]
    )
    coupled = point_transform(params, patches, width=8)
    plain = point_transform(no_coupler, patches, width=8)
    assert np.max(np.abs(coupled - plain)) > 2e-3
    # Saturated primaries separate further with DIR coupling.
    chroma_coupled = coupled.max(axis=1) - coupled.min(axis=1)
    chroma_plain = plain.max(axis=1) - plain.min(axis=1)
    assert np.all(chroma_coupled >= chroma_plain - 1e-5)
    # Neutral grey is invariant because the coupler rows sum to zero.
    grey = np.array([[0.18, 0.18, 0.18], [1.0, 1.0, 1.0]])
    assert np.allclose(point_transform(params, grey, width=8), point_transform(no_coupler, grey, width=8), atol=1e-5)


@pytest.mark.parametrize("stock_id", PRIMARY_IDS)
def test_halation_energy_bounds(stock_id):
    params = STOCKS[stock_id]
    # Below the scene-linear threshold no halation is added at all.
    dim = np.full((16, 16, 3), 0.8)
    composed_dim = halation_composite(dim, params, width=16)
    assert np.allclose(composed_dim, dim, atol=1e-7)

    # A bright highlight above 1.0 produces a finite, bounded warm R>G>B halo.
    scene = np.zeros((32, 32, 3))
    scene[16, 16] = 4.0
    composed = halation_composite(scene, params, width=32)
    assert np.all(np.isfinite(composed))
    added = composed - scene
    tint = np.asarray(params["halationTint"][:3], dtype=np.float64)
    total_added = added.sum(axis=(0, 1))
    excess_energy = float(np.maximum(luma(scene) - params["halationThreshold"], 0.0).sum())
    expected = params["halationStrength"] * excess_energy * tint
    assert np.all(total_added > 0.0)
    assert total_added[0] > total_added[1] > total_added[2]
    assert np.allclose(total_added, expected, rtol=0.12, atol=1e-6)
    assert np.max(composed) <= 4.0 + params["halationStrength"] * excess_energy * float(tint.max())


def test_extreme_hdr_and_edge_inputs_finite():
    edge_inputs = np.array(
        [
            [0.0, 0.0, 0.0],
            [-0.5, -1.0, 0.0],
            [-1e3, -1e3, -1e3],
            [65504.0, 65504.0, 65504.0],
            [1e6, 1e6, 1e6],
            [float("nan"), 0.2, 0.2],
            [float("inf"), float("-inf"), 0.2],
            [16.0, 0.0001, 4.0],
        ]
    )
    for stock_id, params in STOCKS.items():
        out = point_transform(params, edge_inputs, width=8)
        assert np.all(np.isfinite(out)), f"non-finite output for {stock_id}"
        assert np.all(out >= 0.0) and np.all(out <= 1.0)
        zero_row = out[0]
        negative_row = out[1]
        assert np.allclose(zero_row, negative_row, atol=1e-6)
        assert luma(out[3]) >= luma(out[0]) - 1e-6
        assert luma(out[4]) >= luma(out[0])


def test_halation_below_highlight_threshold_exact_zero():
    for params in STOCKS.values():
        scene = np.full((8, 8, 3), 0.99)
        composed = halation_composite(scene, params, width=8)
        assert np.allclose(composed, scene, atol=1e-7)


def test_grain_encode_finite_and_restrained():
    params = STOCKS["vision3_500t_2383"]
    width = 48
    height = 48
    for level in (0.005, 0.18, 0.98, 1.0, 1.25):
        base = np.full((height, width, 3), level)
        u = make_uniforms(params, width, height, seed=1234, grain_enabled=True)
        display = grain_encode_uniform(base, u)
        assert np.all(np.isfinite(display))
        assert np.all(display >= 0.0) and np.all(display <= 1.0)
    mid_u = make_uniforms(params, width, height, seed=1234, grain_enabled=True)
    mid_display = grain_encode_uniform(np.full((height, width, 3), 0.18), mid_u)
    shadow_display = grain_encode_uniform(np.full((height, width, 3), 0.005), mid_u)
    spec_display = grain_encode_uniform(np.full((height, width, 3), 0.98), mid_u)
    clip_display = grain_encode_uniform(np.full((height, width, 3), 1.0), mid_u)
    mid_std = float(np.std(mid_display))
    shadow_std = float(np.std(shadow_display))
    spec_std = float(np.std(spec_display))
    # Raised base grain amplitude: visible organic dye-cloud texture at midtone
    # viewing size (~0.018 sRGB std for Vision3 500T, previously ~0.010).
    assert 0.012 < mid_std < 0.028, f"midtone grain out of range: {mid_std}"
    assert shadow_std < mid_std * 0.35, f"shadow grain not tapered: {shadow_std}"
    assert spec_std < mid_std * 0.10, f"specular grain not tapered: {spec_std}"
    assert float(np.std(clip_display)) < 1e-6, "clipped highlight >1.0 must be grain-free"
    # Grain disabled leaves the encode clean.
    clean_u = make_uniforms(params, width, height, seed=1234, grain_enabled=False)
    clean = grain_encode_uniform(np.full((height, width, 3), 0.18), clean_u)
    assert float(np.std(clean)) < 1e-9


def test_grain_resolution_gauge_invariant():
    params = STOCKS["vision3_500t_2383"]

    def mid_std(width: int, height: int) -> float:
        u = make_uniforms(params, width, height, seed=1234, grain_enabled=True)
        display = grain_encode_uniform(np.full((height, width, 3), 0.18), u)
        return float(np.std(display))

    # 12 MP long edge = 4032 px (gauge 1.0); 48 MP long edge = 8064 px (gauge 2.0).
    # Variance-preserving bilinear normalization keeps grain strength identical so
    # fine dye-cloud grain is not washed into mush on high-resolution exports.
    std_12mp = mid_std(4032, 16)
    std_48mp = mid_std(8064, 16)
    assert 0.012 < std_12mp < 0.028
    assert 0.9 < (std_48mp / std_12mp) < 1.1, (
        f"grain washed out across resolution: 12MP={std_12mp}, 48MP={std_48mp}"
    )
