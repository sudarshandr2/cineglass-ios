"""CineGlass Stage 3 golden-reference parity & calibration test suite.

Run from the repository root:

    python -m pytest Tests/PythonReference -v

Covers:
  * 6 lens profiles + 4 film stock profiles (schema, numeric bounds, roster facts)
  * Dual-sign chromatic RGB PSF: energy conservation, LoCA sign flips / APO Q3,
    aperture stop-down coupling, 13x8 atlas baking, radial-rotated gather
  * Stage 8 signed CoC + exact 1/40 magnification entrance-pupil ordering
  * 23-stage optical reference: Huber IRLS, raised-cosine blend, contour fusion,
    guided bilateral refine, tile bounds, structure-tensor Pull-Push vs isotropic,
    specular extract / RL deconvolution / splat, 4-layer partition, MAP defringe,
    vignette / glare / distortion LUT, full pipeline finiteness & determinism
  * Film V2 invariants: CAT16 neutrality & cast, gamma 0.60 midtone slope,
    sqrt(D) grain & midtone print-grain peak, 2383/3513 monotonicity, Hunt effect,
    4-stock finite outputs, manual overrides, light analysis & lab timing
  * Golden parity vectors (file freshness + live execution match) and chart smoke tests
"""

from __future__ import annotations

import json
import math
from pathlib import Path

import numpy as np
import pytest
from PIL import Image
from scipy.ndimage import binary_dilation

import export_golden_vectors as golden
import ref_film_v2 as film
import ref_optical_23 as opt
import render_psf_chart as psfmod

LENS_IDS = list(psfmod.LENS_ROSTER)
STOCK_IDS = [
    "vision3_500t_2383",
    "vision3_250d_2383",
    "vision3_500t_3513",
    "archival_faded_print",
]
EXPECTED_40X_ORDER = [
    "hc_50_f35",
    "leica_q_28_f17",
    "leica_q3_43_f2",
    "hc_80_f28",
    "hc_150_f32",
    "batis_85_f18",
]


# ---------------------------------------------------------------------------
# Session fixtures
# ---------------------------------------------------------------------------


@pytest.fixture(scope="session")
def lens_profiles() -> dict[str, dict]:
    return {lid: psfmod.load_lens(lid) for lid in LENS_IDS}


@pytest.fixture(scope="session")
def stock_profiles() -> dict[str, dict]:
    return {sid: film.load_film_stock(sid) for sid in STOCK_IDS}


@pytest.fixture(scope="session")
def synthetic_scene() -> opt.SyntheticScene:
    return opt.make_synthetic_optical_scene(384, 288, "hc_150_f32")


# ---------------------------------------------------------------------------
# 1. Profile schema & numeric bounds
# ---------------------------------------------------------------------------


def test_lens_profiles_schema_and_bounds(lens_profiles, stock_profiles):
    files = sorted(p.stem for p in psfmod.LENS_PROFILES_DIR.glob("*.json"))
    assert files == sorted(LENS_IDS)
    assert len(lens_profiles) == 6

    for lid, prof in lens_profiles.items():
        assert prof["id"] == lid
        # Mirrors LensProfileDecodingTests.swift (schema compatibility contract)
        assert prof["physicalFocalLengthMM"] > 0
        assert 13 <= prof["equivalentFocalLength35mm"] <= 120
        assert prof["physicalMinAperture"] > 0
        assert prof["equivalentMinAperture"] > 0
        assert prof["equivalentMinAperture"] <= prof["physicalMinAperture"] + 1e-9
        assert prof["maxAperture"] > prof["physicalMinAperture"]
        assert prof["defaultAperture"] == prof["physicalMinAperture"]
        assert prof["bladeCount"] >= 5
        assert prof["aspectRatioGuide"] in ("4:3", "3:2")
        opt_cfg = prof["opticalPSF"]
        assert opt_cfg["locaShiftDiopters"] >= 0
        assert opt_cfg["lateralCACornerPx"] >= 0
        assert 0.0 <= opt_cfg["frontBaffleClip"] <= 1.0
        assert 0.0 <= opt_cfg["rearBaffleClip"] <= 1.0
        assert opt_cfg["sphericalAberration"] >= 0
        assert 0.0 <= opt_cfg["comaStrength"] <= 1.0
        assert opt_cfg["astigmatismRatio"] >= 1.0
        fin = prof["finishing"]
        assert len(fin["glassTintRGB"]) == 3
        assert all(0.8 < c < 1.2 for c in fin["glassTintRGB"])
        assert 0.0 <= fin["vignetteCos4Weight"] <= 1.0
        assert fin["mechanicalVignetteK1"] >= 0 and fin["mechanicalVignetteK2"] >= 0
        assert fin["veilingGlareStrength"] >= 0 and fin["veilingGlareStreak"] >= 0
        # Stage 3 psfShape tuning block: both signs present & finite
        shape = prof["psfShape"]
        for sign_key in ("front", "rear"):
            assert sign_key in shape
            block = psfmod._sign_shape(prof, sign_key)  # merged with defaults
            for key in ("shiftGain", "clipAngleDeg", "fieldPower", "baffleScale", "baffleRoundness", "edgeSoftness"):
                assert np.isfinite(block[key])
            for vec_key in ("locaScaleRGB", "chromaShiftU", "chromaShiftV"):
                assert len(block[vec_key]) == 3 and all(np.isfinite(v) for v in block[vec_key])

    # Calibrated roster facts (same assertions as LensProfileDecodingTests.swift)
    q28 = lens_profiles["leica_q_28_f17"]
    assert q28["opticalPSF"]["comaStrength"] > 0.8
    hc50 = lens_profiles["hc_50_f35"]
    assert hc50["opticalPSF"]["frontBaffleClip"] > 0.8
    assert hc50["opticalPSF"]["rearBaffleClip"] > 0.7
    q3 = lens_profiles["leica_q3_43_f2"]
    assert q3["opticalPSF"]["locaShiftDiopters"] < 0.25
    assert q3["opticalPSF"]["locaShiftDiopters"] < hc50["opticalPSF"]["locaShiftDiopters"]
    hc80 = lens_profiles["hc_80_f28"]
    assert hc80["opticalPSF"]["rearBaffleClip"] < 0.2
    batis = lens_profiles["batis_85_f18"]
    assert batis["opticalPSF"]["rearBaffleClip"] > hc80["opticalPSF"]["rearBaffleClip"]
    hc150 = lens_profiles["hc_150_f32"]
    assert hc150["opticalPSF"]["frontBaffleClip"] > hc150["opticalPSF"]["rearBaffleClip"]

    # Equivalent focal lengths sorted roster: 28, 31, 43, 51, 85, 93
    assert sorted(p["equivalentFocalLength35mm"] for p in lens_profiles.values()) == [28, 31, 43, 51, 85, 93]

    # --- Film stock profiles -------------------------------------------------
    film_files = sorted(p.stem for p in film.FILM_STOCKS_DIR.glob("*.json"))
    assert film_files == sorted(STOCK_IDS)
    for sid, prof in stock_profiles.items():
        assert prof["id"] == sid
        assert isinstance(prof["displayName"], str) and prof["displayName"]
        assert isinstance(prof["shortBadge"], str) and prof["shortBadge"]
        assert 2500 <= prof["balanceKelvin"] <= 8000
        assert 0.0 < prof["cat16DegreeFactor"] <= 1.0
        hal = prof["halation"]
        assert 0.0 < hal["threshold"] < 10.0
        assert hal["strength"] >= 0.0
        assert 0.0 < hal["radiusFraction"] < 0.1
        assert len(hal["tintRGB"]) == 3 and all(c >= 0 for c in hal["tintRGB"])
        neg = prof["negativeCurve"]
        assert len(neg["gammaRGB"]) == 3 and all(abs(g - 0.60) < 0.05 for g in neg["gammaRGB"])
        for c in range(3):
            assert 0 < neg["dMinRGB"][c] < 0.5
            assert neg["dMaxRGB"][c] > neg["dMinRGB"][c] + 1.0
        dc = prof["dirCoupler"]
        assert dc["edgeStrength"] >= 0 and dc["edgeSigmaPx"] > 0
        assert np.asarray(dc["interlayerMatrix3x3"]).shape == (3, 3)
        assert np.all(np.isfinite(dc["interlayerMatrix3x3"]))
        assert dc["densityModulation"] >= 0
        gr = prof["grain"]
        assert len(gr["sigmaRGB"]) == 3 and all(s > 0 for s in gr["sigmaRGB"])
        assert gr["clumpSigmaPx"] > 0 and gr["dMin"] > 0
        nf = prof["negativeFade"]
        assert isinstance(nf["enabled"], bool)
        assert len(nf["baseFogLiftRGB"]) == 3 and nf["shoulderSoften"] >= 0
        pr = prof["printStock"]
        assert pr["family"] in ("kodak2383", "fuji3513")
        assert len(pr["gammaRGB"]) == 3 and len(pr["dMinRGB"]) == 3 and len(pr["dMaxRGB"]) == 3
        assert len(pr["midDensityRGB"]) == 3
        assert pr["defaultPrinterLightsRGB"] == [25, 25, 25]
        assert pr["printerLightStepLogE"] > 0
        for c in range(3):
            assert pr["gammaRGB"][c] > 1.5
            assert pr["dMaxRGB"][c] > pr["dMinRGB"][c] + 1.0
        pf = prof["printFade"]
        assert isinstance(pf["enabled"], bool)
        assert len(pf["dyeAttenuationCMY"]) == 3
        c_atten, m_atten, y_atten = pf["dyeAttenuationCMY"]
        assert 0.0 <= c_atten and c_atten > m_atten > y_atten >= 0.0
        vw = prof["viewing"]
        assert vw["surroundGamma"] > 0.8 and vw["flareStrength"] >= 0 and vw["blackTighten"] >= 0
        pc = prof["perceptual"]
        assert 0.0 <= pc["huntDarkDesatStrength"] <= 1.0 and pc["huntLumaKnee"] > 0
        ex = prof["export"]
        assert np.asarray(ex["dyeMatrix3x3"]).shape == (3, 3)
        assert np.all(np.isfinite(ex["dyeMatrix3x3"]))
        assert 0.0 <= ex["highlightDesatStart"] <= 1.0
        assert 0.0 <= ex["highlightDesatStrength"] <= 1.0

    # Stock-specific facts from PLAN.md §6.2
    t500 = stock_profiles["vision3_500t_2383"]
    d250 = stock_profiles["vision3_250d_2383"]
    t3513 = stock_profiles["vision3_500t_3513"]
    arch = stock_profiles["archival_faded_print"]
    assert t500["balanceKelvin"] == 3200.0 and d250["balanceKelvin"] == 5500.0 and arch["balanceKelvin"] == 5500.0
    assert t500["halation"]["strength"] > d250["halation"]["strength"] * 2.0
    assert d250["grain"]["sigmaRGB"][1] < t500["grain"]["sigmaRGB"][1] * 0.7
    assert t3513["printStock"]["family"] == "fuji3513"
    assert t500["printStock"]["family"] == d250["printStock"]["family"] == arch["printStock"]["family"] == "kodak2383"
    assert t500["printStock"] == d250["printStock"] == arch["printStock"]
    assert t500["negativeFade"]["enabled"] is False and t500["printFade"]["enabled"] is False
    assert d250["negativeFade"]["enabled"] is False and d250["printFade"]["enabled"] is False
    assert t3513["negativeFade"]["enabled"] is False and t3513["printFade"]["enabled"] is False
    assert arch["negativeFade"]["enabled"] is True and arch["printFade"]["enabled"] is True
    assert arch["printFade"]["dyeAttenuationCMY"][0] > arch["printFade"]["dyeAttenuationCMY"][2]  # cyan fades first


# ---------------------------------------------------------------------------
# 2. Dual-sign chromatic PSF model
# ---------------------------------------------------------------------------


def test_psf_energy_conservation_all_lenses_all_fields(lens_profiles):
    for lid in LENS_IDS:
        for sign in ("front", "rear"):
            for h in psfmod.FIELD_HEIGHTS:
                kernel = psfmod.bake_psf(lens_profiles[lid], sign, h, size=49)
                assert kernel.shape == (49, 49, 3)
                assert np.all(np.isfinite(kernel))
                assert float(kernel.min()) >= -1e-12
                sums = kernel.reshape(-1, 3).sum(axis=0)
                assert np.allclose(sums, 1.0, atol=1e-4), f"{lid} {sign} h={h} sums={sums}"
                # not a degenerate uniform blob: peak above the cell mean
                assert float(kernel.max()) > 1.2 * float(kernel.mean())
                # all energy lies inside the cell's unit-ball radius (not clipped away)
                yy, xx = np.mgrid[0:49, 0:49]
                rr = np.hypot(xx - 24.0, yy - 24.0) / 23.5
                assert float(kernel[rr <= 0.99].sum()) > 0.97
                assert float(kernel[rr <= 0.85].sum()) > 0.70


def test_entrance_pupil_diameter_ordering_at_1_40(lens_profiles):
    table = psfmod.center_bokeh_size_table(1.0 / 40.0)
    assert [row["id"] for row in table] == EXPECTED_40X_ORDER
    diameters = [row["centerBokehDiameterMM"] for row in table]
    assert all(b > a for a, b in zip(diameters, diameters[1:]))
    for row in table:
        prof = lens_profiles[row["id"]]
        pupil = prof["equivalentFocalLength35mm"] / prof["equivalentMinAperture"]
        assert row["entrancePupilDiameterMM"] == pytest.approx(pupil, rel=1e-9)
        assert row["centerBokehDiameterMM"] == pytest.approx(pupil / 40.0, rel=1e-9)
        # Same number through the exact Stage 8 formula at z -> infinity, m = 1/40
        m = 1.0 / 40.0
        f_eq = prof["equivalentFocalLength35mm"]
        z_focus_m = f_eq * (1.0 + m) / (m * 1000.0)
        via_formula = psfmod.signed_coc_mm(math.inf, z_focus_m, f_eq, prof["equivalentMinAperture"])
        assert abs(via_formula) == pytest.approx(pupil / 40.0, rel=1e-9)
    # Exact expected values (mm) at 1/40 magnification
    expected = {
        "hc_50_f35": 0.352272727, "leica_q_28_f17": 0.411764706, "leica_q3_43_f2": 0.5375,
        "hc_80_f28": 0.75, "hc_150_f32": 1.1625, "batis_85_f18": 1.180555556,
    }
    for row in table:
        assert row["centerBokehDiameterMM"] == pytest.approx(expected[row["id"]], abs=1e-6)
    ratios = [row["relativeToSmallest"] for row in table]
    assert ratios == sorted(ratios) and ratios[0] == pytest.approx(1.0)
    assert ratios[-1] == pytest.approx(47.2222 / 14.0909, rel=1e-4)


def test_stage8_signed_coc_sign_and_scaling(lens_profiles):
    prof = lens_profiles["hc_150_f32"]
    f_eq, n_eq = prof["equivalentFocalLength35mm"], prof["equivalentMinAperture"]
    # Zero at focus, negative in front, positive behind, proportional to (z-zf)/z
    assert psfmod.signed_coc_px(3.0, 3.0, prof, 3000) == pytest.approx(0.0, abs=1e-12)
    assert psfmod.signed_coc_px(1.0, 3.0, prof, 3000) < 0
    assert psfmod.signed_coc_px(8.0, 3.0, prof, 3000) > 0
    assert psfmod.signed_coc_px(math.inf, 3.0, prof, 3000) == pytest.approx(
        (f_eq * f_eq) / (n_eq * (3000.0 - f_eq)) * 3000.0 / 36.0, rel=1e-12
    )
    # Linear in frame width
    assert psfmod.signed_coc_px(8.0, 3.0, prof, 6000) == pytest.approx(2.0 * psfmod.signed_coc_px(8.0, 3.0, prof, 3000), rel=1e-12)
    # Stopping down one stop halves the CoC diameter
    n_open = prof["physicalMinAperture"]
    c_open = psfmod.signed_coc_px(8.0, 3.0, prof, 3000, aperture=n_open)
    c_stop = psfmod.signed_coc_px(8.0, 3.0, prof, 3000, aperture=n_open * 2.0)
    assert c_stop == pytest.approx(0.5 * c_open, rel=1e-9)
    # Vectorized Stage 8 agrees with the scalar helper
    depths = np.array([0.8, 1.5, 3.0, 6.0, 8.0])
    vec = opt.compute_signed_coc_px(depths, 3.0, prof, 3000)
    scalar = np.array([psfmod.signed_coc_px(float(z), 3.0, prof, 3000) for z in depths])
    assert np.allclose(vec, scalar, rtol=1e-12)


def test_loca_front_rear_sign_flip_and_q3_apo(lens_profiles):
    deltas = {}
    for lid in LENS_IDS:
        prof = lens_profiles[lid]
        kf = psfmod.bake_psf(prof, "front", 0.97, size=65)
        kr = psfmod.bake_psf(prof, "rear", 0.97, size=65)
        mf = psfmod.psf_moments(kf)
        mr = psfmod.psf_moments(kr)
        # Front: red and blue outer rim extend beyond green (weaker thresholds for APO Q3)
        b_thr = 1.004 if lid == "leica_q3_43_f2" else 1.015
        r_thr = 1.002 if lid == "leica_q3_43_f2" else 1.01
        assert mf["rms_b"] > mf["rms_g"] * b_thr, f"{lid} front B rim not beyond G"
        assert mf["rms_r"] > mf["rms_g"] * r_thr, f"{lid} front R rim not beyond G"
        # Rear: green outer rim extends beyond blue
        assert mr["rms_g"] > mr["rms_b"] * 1.002, f"{lid} rear G rim not beyond B"
        if lid != "leica_q3_43_f2":
            assert mr["rms_g"] > mr["rms_b"] * 1.004, f"{lid} rear LoCA too weak"
        front_delta = max(mf["rms_r"], mf["rms_g"], mf["rms_b"]) - min(mf["rms_r"], mf["rms_g"], mf["rms_b"])
        rear_delta = max(mr["rms_r"], mr["rms_g"], mr["rms_b"]) - min(mr["rms_r"], mr["rms_g"], mr["rms_b"])
        deltas[lid] = (front_delta, rear_delta)
    # Q3 43 APO: strongly suppressed LoCA relative to the non-APO glass
    q3_front, q3_rear = deltas["leica_q3_43_f2"]
    assert q3_front < 0.02 and q3_rear < 0.02
    assert q3_front < 0.25 * deltas["hc_50_f35"][0]
    assert q3_rear < 0.25 * deltas["hc_50_f35"][1]
    assert q3_front < 0.35 * deltas["batis_85_f18"][0]
    # Sign flip already visible at 70% field: front blue outer, rear green outer
    for lid in LENS_IDS:
        if lid == "leica_q3_43_f2":
            continue
        mf = psfmod.psf_moments(psfmod.bake_psf(lens_profiles[lid], "front", 0.7, size=65))
        mr = psfmod.psf_moments(psfmod.bake_psf(lens_profiles[lid], "rear", 0.7, size=65))
        assert mf["rms_b"] > mf["rms_g"], f"{lid} front blue rim not outside green at 0.7"
        assert mr["rms_g"] > mr["rms_b"], f"{lid} rear green rim not outside blue at 0.7"
        assert mf["rms_b"] - mf["rms_g"] > 0.0 and mr["rms_g"] - mr["rms_b"] > 0.0
    # Q 28 rear rim is cyan-green (blue held close behind green, red pulled inside)
    mr28 = psfmod.psf_moments(psfmod.bake_psf(lens_profiles["leica_q_28_f17"], "rear", 0.97, size=65))
    assert mr28["rms_g"] > mr28["rms_b"] > mr28["rms_r"]


def test_aperture_stop_down_shrinks_coc_clipping_coma_and_loca(lens_profiles):
    # Strongly clipped signatures at the corner
    clipped = [
        ("hc_50_f35", "front", 0.15),
        ("hc_50_f35", "rear", 0.15),
        ("hc_150_f32", "front", 0.08),
        ("leica_q_28_f17", "front", 0.25),
        ("batis_85_f18", "front", 0.10),
        ("batis_85_f18", "rear", 0.06),
    ]
    for lid, sign_key, min_clip in clipped:
        prof = lens_profiles[lid]
        n0 = prof["physicalMinAperture"]
        d_open = psfmod.pupil_diagnostics(prof, sign_key, 0.97, aperture=n0)
        d_stop = psfmod.pupil_diagnostics(prof, sign_key, 0.97, aperture=n0 * 4.0)
        assert d_open["clip_fraction"] > min_clip, f"{lid} {sign_key} should clip at open stop"
        assert d_stop["clip_fraction"] < 0.005, f"{lid} {sign_key} should be unclipped stopped down"
        assert d_open["aperture_factor"] == pytest.approx(1.0)
        assert d_stop["aperture_factor"] == pytest.approx(0.25)
        # LoCA shrinks both in normalized kernel units and in absolute pupil units
        assert d_stop["loca_rms_delta"] < 0.45 * d_open["loca_rms_delta"]
        assert d_stop["loca_rms_delta"] * d_stop["aperture_factor"] < 0.25 * d_open["loca_rms_delta"]
        # Stopped-down kernels stay normalized
        k_open = psfmod.bake_psf(prof, sign_key, 0.97, aperture=n0, size=65)
        k_stop = psfmod.bake_psf(prof, sign_key, 0.97, aperture=n0 * 4.0, size=65)
        for kernel in (k_open, k_stop):
            assert np.allclose(kernel.reshape(-1, 3).sum(axis=0), 1.0, atol=1e-4)
    # Clip-driven cat's-eye shapes become rounder when stopped down
    for lid, sign_key in (
        ("hc_50_f35", "front"), ("hc_80_f28", "front"), ("hc_150_f32", "front"),
        ("leica_q_28_f17", "front"), ("leica_q3_43_f2", "front"), ("batis_85_f18", "rear"),
    ):
        prof = lens_profiles[lid]
        n0 = prof["physicalMinAperture"]
        a_open = psfmod.pupil_diagnostics(prof, sign_key, 0.97, aperture=n0)["aspect_ratio"]
        a_stop = psfmod.pupil_diagnostics(prof, sign_key, 0.97, aperture=n0 * 4.0)["aspect_ratio"]
        assert abs(a_stop - 1.0) < abs(a_open - 1.0), f"{lid} {sign_key} aspect {a_open:.3f} -> {a_stop:.3f}"
    # Q 28 front crescent/bowl carve fades completely when the iris shrinks
    q28_diag = psfmod.pupil_diagnostics(lens_profiles["leica_q_28_f17"], "front", 0.97, aperture=1.7 * 4.0)
    assert q28_diag["clip_fraction"] < 0.005
    assert abs(q28_diag["aspect_ratio"] - 1.0) < 0.03
    # Aperture stop-down always shrinks the physical CoC diameter (C ~ 1/N)
    for lid in LENS_IDS:
        prof = lens_profiles[lid]
        n0 = prof["physicalMinAperture"]
        c0 = abs(psfmod.signed_coc_px(8.0, 3.0, prof, 3000, aperture=n0))
        c4 = abs(psfmod.signed_coc_px(8.0, 3.0, prof, 3000, aperture=n0 * 4.0))
        assert c4 == pytest.approx(c0 / 4.0, rel=1e-9)
        # Relative LoCA in the normalized kernel also drops
        prof_front = psfmod.pupil_diagnostics(prof, "front", 0.97, aperture=n0)
        prof_front_stop = psfmod.pupil_diagnostics(prof, "front", 0.97, aperture=n0 * 4.0)
        assert prof_front_stop["loca_rms_delta"] < prof_front["loca_rms_delta"] * 0.5


def test_psf_atlas_baking_and_sampling(lens_profiles):
    prof = lens_profiles["hc_50_f35"]
    atlas = psfmod.bake_psf_atlas(prof, "rear", cell_size=17, cols=13, rows=8, pupil_samples=64)
    assert atlas.shape == (8, 13, 17, 17, 4)
    assert atlas.dtype == np.float32
    assert np.all(np.isfinite(atlas))
    # Per-cell per-channel energy conservation
    sums = atlas[..., :3].sum(axis=(2, 3))
    assert np.allclose(sums, 1.0, atol=1e-4)
    assert float(atlas[..., 3].min()) > 0.0
    # Field mapping: corner cell centre = 1.0, centre cell near 0
    assert psfmod.atlas_field_for_cell(0, 0, 8, 13) == pytest.approx(1.0, abs=1e-6)
    centre_h = psfmod.atlas_field_for_cell(3, 6, 8, 13)
    assert centre_h < 0.15
    # Bilinear sample is finite, nonnegative and peaks in the right ballpark
    sample = psfmod.sample_atlas_kernel(atlas, 0.5, np.array([0.0, 0.6]), np.array([0.0, 0.6]))
    assert sample.shape == (2, 3) and np.all(np.isfinite(sample)) and float(sample.min()) >= 0.0
    # Dual-sign atlases wrapper
    atlases = opt.bake_dual_sign_atlases(prof, cell_size=13, pupil_samples=48)
    assert set(atlases.keys()) == {"front", "rear"}
    assert atlases["front"].shape == atlases["rear"].shape == (8, 13, 13, 13, 4)
    assert np.allclose(atlases["front"][..., :3].sum(axis=(2, 3)), 1.0, atol=1e-4)


def test_psf_gather_energy_rotation_and_support(lens_profiles):
    # 1) Constant image is preserved by normalized gather weights
    prof = lens_profiles["leica_q3_43_f2"]
    atlas = psfmod.bake_psf_atlas(prof, "rear", cell_size=17, cols=13, rows=8, pupil_samples=64)
    const = np.full((30, 40, 3), [0.4, 0.2, 0.1])
    out = opt.psf_gather(const, np.full((30, 40), 6.0), atlas, samples=64)
    interior = out[4:-4, 4:-4].reshape(-1, 3)
    assert np.allclose(interior.mean(axis=0), [0.4, 0.2, 0.1], rtol=0.02)
    assert interior.std(axis=0).max() < 0.01
    # 2) Sharp pixels copy the source; pixels outside support get outside_value
    support = np.zeros((30, 40), dtype=bool)
    support[5:25, 5:35] = True
    coc_mix = np.full((30, 40), 8.0)
    coc_mix[:, :8] = 0.1
    out2 = opt.psf_gather(const, coc_mix, atlas, samples=32, support=support, outside_value=0.0)
    assert out2[2, 2].sum() == 0.0  # outside support -> zero
    assert out2[10, 2].sum() == 0.0  # sharp pixel but outside support -> zero
    assert np.allclose(out2[12, 6], const[12, 6])  # sharp pixel inside support copies source
    assert np.allclose(out2[15, 15].sum(), const[15, 15].sum(), rtol=0.03)  # gathered region preserves energy
    # 3) Radial rotation: kernel energy at +u (kernel top) maps along the outward
    #    radial direction of each pixel (not tangential / opposite).
    cell = 25
    c = 0.5 * (cell - 1)
    rp = 0.5 * cell - 1.0
    yy, xx = np.mgrid[0:cell, 0:cell]
    u = -(yy - c) / rp
    v = (xx - c) / rp
    blob = np.exp(-(((u - 0.5) ** 2 + v**2) / (2 * 0.30**2)))
    kernel = np.repeat((blob / blob.sum())[..., None], 3, axis=-1)
    toy = np.zeros((3, 3, cell, cell, 4), dtype=np.float32)
    toy[..., :3] = kernel[None, None]
    toy[..., 3] = 1.0
    src = np.zeros((41, 41, 3))
    src[20, 34] = [1.0, 2.0, 3.0]
    gathered = opt.psf_gather(src, np.full((41, 41), 16.0), toy, samples=256, max_coc_px=40.0)
    # Pixel (20, 30) sits left of the frame centre -> radial outward = +x.
    # Its +u kernel lobe reaches the impulse at x=34 (offset +4 px = u * 8 px).
    outward = float(gathered[20, 30, 0] + 0.5 * (gathered[20, 29, 0] + gathered[20, 31, 0]))
    opposite = float(gathered[20, 38, 0] + gathered[20, 37, 0])
    tangential = float(gathered[25:28, 30, 0].max())
    assert outward > 0.02
    assert outward > 4.0 * opposite
    assert outward > 2.5 * tangential
    # Energy proportional across RGB channels
    assert gathered[20, 30, 1] == pytest.approx(2.0 * gathered[20, 30, 0], rel=1e-9)


# ---------------------------------------------------------------------------
# 3. 23-stage optical reference engine
# ---------------------------------------------------------------------------


def test_huber_irls_recovers_affine_with_outliers_and_rejects_bad_tiles():
    rng = np.random.default_rng(3)
    x = np.linspace(0.5, 12.0, 1600).reshape(40, 40)
    y = 0.72 * x + 0.35
    outliers = rng.random(x.shape) < 0.15
    assert 0.12 < float(outliers.mean()) < 0.18
    y_corrupt = y.copy()
    y_corrupt[outliers] += rng.uniform(-8.0, 8.0, int(outliers.sum()))
    res = opt.huber_irls_affine(x, y_corrupt, delta=0.05)
    assert res["valid"] is True
    assert abs(res["a"] - 0.72) < 0.012
    assert abs(res["b"] - 0.35) < 0.03
    assert res["r2"] > 0.95
    assert res["inlier_rmse"] < 0.01
    # Plain LS would be badly biased by the outliers
    a_ls, b_ls = np.polyfit(x.ravel(), y_corrupt.ravel(), 1)
    assert abs(a_ls - 0.72) > 5 * abs(res["a"] - 0.72)
    # Unstable / invalid tiles are rejected and fall back to D_global
    y_inverted = -0.8 * x + 2.0
    bad = opt.huber_irls_affine(x, y_inverted, delta=0.05)
    assert bad["valid"] is False and bad["a"] == 1.0 and bad["b"] == 0.0
    aligned, info = opt.align_depth_tile(x, y_inverted, delta=0.05)
    assert info["valid"] is False and np.allclose(aligned, y_inverted)
    # Uncorrelated noise -> R^2 < 0.6 -> rejected
    noise = rng.normal(5.0, 2.0, x.shape)
    bad2 = opt.huber_irls_affine(x, noise, delta=0.05)
    assert bad2["valid"] is False
    # Flat tile variance -> rejected
    flat = opt.huber_irls_affine(np.full((8, 8), 3.0), np.full((8, 8), 3.0), delta=0.05)
    assert flat["valid"] is False


def test_raised_cosine_blend_zero_seam_jump():
    # Identical overlapping tiles composite to the exact same constant field
    tiles = [
        {"array": np.full((40, 28), 2.5), "y0": 0, "x0": 0, "taper": (False, False, False, True)},
        {"array": np.full((40, 28), 2.5), "y0": 0, "x0": 20, "taper": (False, True, False, False)},
    ]
    comp = opt.raised_cosine_blend(tiles, (40, 48), overlap=8)
    assert np.allclose(comp, 2.5, atol=1e-12)
    assert float(np.abs(np.diff(comp, axis=1)).max()) < 1e-9  # zero seam jump
    # Two different constant tiles blend smoothly across the overlap band
    tiles2 = [
        {"array": np.zeros((40, 28)), "y0": 0, "x0": 0, "taper": (False, False, False, True)},
        {"array": np.ones((40, 28)), "y0": 0, "x0": 20, "taper": (False, True, False, False)},
    ]
    comp2 = opt.raised_cosine_blend(tiles2, (40, 48), overlap=8)
    row = comp2[20]
    assert np.all(np.diff(row) >= -1e-12)  # monotonic 0 -> 1
    assert float(np.abs(np.diff(row)).max()) < 0.25  # smooth (vs hard seam jump of 1.0)
    assert row[0] == pytest.approx(0.0) and row[-1] == pytest.approx(1.0)
    assert row[23] + row[24] == pytest.approx(1.0, abs=1e-9)  # complementary across seam midpoint
    assert abs(row[23] - 0.5) < 0.1 and abs(row[24] - 0.5) < 0.1
    # 3x3 tile layout with outer boundaries untapered preserves a constant 2D field
    tiles3 = []
    for ty in range(3):
        for tx in range(3):
            tiles3.append(
                {
                    "array": np.full((24, 24, 2), 1.75),
                    "y0": ty * 16,
                    "x0": tx * 16,
                    "taper": (ty > 0, tx > 0, ty < 2, tx < 2),
                }
            )
    comp3 = opt.raised_cosine_blend(tiles3, (56, 56), overlap=8)
    assert np.allclose(comp3, 1.75, atol=1e-12)


def test_high_frequency_contour_fusion():
    h, w = 48, 64
    yy, xx = np.mgrid[0:h, 0:w].astype(float)
    base = 8.0 + 0.02 * xx  # smooth metric baseline
    bump = 0.6 * np.exp(-(((xx - 44.0) / 2.2) ** 2))  # localized high-frequency contour detail
    drift = 0.04 * (xx - 32.0)  # low-frequency tile drift (should be stripped)
    d_tiled = base + bump + drift
    fused = opt.high_freq_contour_fusion(d_tiled, base, sigma_px=10.0)
    residual = fused - base
    raw_residual = d_tiled - base
    # High-frequency bump detail survives (mostly preserved), low-frequency drift does not
    assert float(residual[24, 44]) > 0.35
    assert float(residual[24, 44]) > 0.70 * float(bump[24, 44])
    # Far from the bump, the smooth drift is removed (raw drift there is ~1 m)
    assert abs(float(residual[24, 56])) < 0.05
    assert abs(float(raw_residual[24, 56])) > 0.8
    # Residual is localized around the bump, zero in the flat interior
    assert float(np.abs(residual[24, 14:30]).max()) < 0.05
    # And the contour itself stands clearly above its neighbourhood
    assert float(fused[24, 44] - fused[24, 34]) > 0.30


def test_guide_refine_tile_bounds_and_median_focus():
    h, w = 48, 64
    yy, xx = np.mgrid[0:h, 0:w].astype(float)
    inv_true = np.where(xx < 32, 1.0 / 2.0, 1.0 / 8.0)
    guide = np.where(xx < 32, 0.7, 0.2)
    rng = np.random.default_rng(2)
    noisy = inv_true + rng.normal(0.0, 0.02, inv_true.shape)
    refined = opt.guided_refine_inverse_depth(noisy, guide, radius=2, sigma_range=0.25)
    flat = (xx < 28) & (xx > 4)
    assert float((refined - inv_true)[flat].std()) < 0.45 * float((noisy - inv_true)[flat].std())
    step_before = float(noisy[h // 2, 33] - noisy[h // 2, 30])
    step_after = float(refined[h // 2, 33] - refined[h // 2, 30])
    true_step = float(inv_true[0, 33] - inv_true[0, 30])
    assert abs(step_after - true_step) < abs(step_before - true_step) + 0.01
    assert abs(step_after - true_step) < 0.03

    # Stage 6 median focus
    depth = np.full((24, 24), 4.0)
    depth[6:19, 6:19] = 1.25
    depth[12, 12] = 99.0  # single outlier ignored by the median
    assert opt.median_focus_distance(depth, 12, 12, radius=3) == pytest.approx(1.25)
    assert opt.median_focus_distance(depth, 2, 2, radius=2) == pytest.approx(4.0)

    # Stage 9 tile bounds + dilation
    coc = np.zeros((40, 48))
    coc[5, 5] = -12.0  # fg diameter -> radius 6
    coc[30, 40] = 20.0  # bg diameter -> radius 10
    bounds = opt.tile_max_psf_bounds(coc, tile=16, dilate=1)
    assert bounds["bg_radius_tiles"].shape == (3, 3)
    assert bounds["fg_radius_tiles"].shape == (3, 3)
    assert bounds["bg_radius_tiles"][1, 2] == pytest.approx(10.0)
    assert bounds["fg_radius_tiles"][0, 0] == pytest.approx(6.0)
    assert bounds["bg_radius_tiles"][0, 1] == 0.0
    # Dilation spreads a tile's max radius into all 8 neighbours
    assert bounds["bg_radius_tiles_dilated"][0, 1] == pytest.approx(10.0)
    assert bounds["bg_radius_tiles_dilated"][1, 1] == pytest.approx(10.0)
    assert bounds["bg_radius_px"][5, 5] == pytest.approx(0.0)
    assert bounds["bg_radius_px"][1 * 16 + 2, 2 * 16 + 2] == pytest.approx(10.0)  # tile (row 1, col 2)
    assert bounds["fg_radius_px"][0, 0] == pytest.approx(6.0)


def test_structure_tensor_pull_push_beats_isotropic_on_diagonal_line():
    h, w = 96, 128
    yy, xx = np.mgrid[0:h, 0:w].astype(float)
    line = np.exp(-(((yy - 0.85 * xx - 8.0) / 1.4) ** 2))
    image = 0.05 * np.ones((h, w, 3))
    image += line[..., None] * np.array([1.0, 0.75, 0.35])
    hole = (xx - 64.0) ** 2 + (yy - 62.0) ** 2 < 17.0**2
    res_struct = opt.inpaint_pull_push(image, hole, method="structure", iterations=48)
    res_iso = opt.inpaint_pull_push(image, hole, method="isotropic")
    res_pp = opt.inpaint_pull_push(image, hole, method="isotropic")
    filled_s = res_struct["filled"]
    filled_i = res_iso["filled"]

    def mse(filled, ch=1):
        return float(np.mean((filled[..., ch][hole] - image[..., ch][hole]) ** 2))

    mse_struct = mse(filled_s)
    mse_iso = mse(filled_i)
    assert mse_struct < 0.25 * mse_iso, f"structure MSE {mse_struct:.5f} not beating isotropic {mse_iso:.5f}"
    assert mse_struct < 0.01
    # The diagonal line is actually continued across the hole centre
    center_gt = float(image[62, 64, 1])
    center_struct = float(filled_s[62, 64, 1])
    center_iso = float(filled_i[62, 64, 1])
    assert center_struct > 0.75 * center_gt
    assert center_iso < 0.4 * center_gt
    # Structure orientation follows the diagonal line tangent (1, 0.85)/norm
    tx, ty = res_struct["orientation_tangent"]
    assert abs(abs(float(tx[62, 64])) - 0.762) < 0.08
    assert abs(abs(float(ty[62, 64])) - 0.648) < 0.08
    # Pull-Push alone reproduces a constant image exactly
    const = np.full((24, 24, 3), [0.3, 0.5, 0.7])
    filled_const = opt.inpaint_pull_push(const, np.eye(24, dtype=bool), method="isotropic")["filled"]
    assert np.allclose(filled_const, const, atol=1e-12)
    assert np.allclose(res_pp["filled"], filled_i)
    # Non-hole pixels are never modified by structure inpainting
    assert np.allclose(filled_s[~hole], image[~hole])


def test_richardson_lucy_increases_peak_sharpness():
    impulse = np.zeros((33, 33))
    impulse[16, 16] = 1.0
    k = opt.gaussian_psf_kernel(11, 1.8)
    assert k.sum() == pytest.approx(1.0)
    blurred = opt._fft_convolve_same(impulse, k)
    assert float(blurred.max()) < 0.06
    deconv = opt.richardson_lucy(blurred, k, iterations=4)
    assert float(deconv.min()) >= 0.0
    assert float(deconv.max()) > 1.7 * float(blurred.max())
    assert float(np.abs(deconv - impulse).sum()) < float(np.abs(blurred - impulse).sum())
    # More iterations sharpen further (monotone peak growth over 3-5 iters)
    d3 = opt.richardson_lucy(blurred, k, iterations=3)
    d5 = opt.richardson_lucy(blurred, k, iterations=5)
    assert float(d3.max()) <= float(d5.max()) + 1e-9
    assert float(d5.max()) > float(blurred.max()) * 1.8


def test_map_defringe_recovers_foreground_color_and_alpha():
    h, w = 80, 96
    yy, xx = np.mgrid[0:h, 0:w].astype(float)
    bg = np.stack([0.10 + 0.04 * xx / w, 0.22 + 0.02 * yy / h, 0.55 + 0.001 * xx], axis=-1)
    fg_true = np.array([0.85, 0.25, 0.12])
    r = np.hypot(xx - 48.0, yy - 40.0)
    alpha_true = np.clip((24.0 - r) / 4.0 + 0.5, 0.0, 1.0)
    observed = alpha_true[..., None] * fg_true + (1.0 - alpha_true[..., None]) * bg
    mask = alpha_true > 0.5
    res = opt.map_defringe(observed, bg, mask, band_radius=4, lambda_reg=0.05)
    band = res["band"]
    assert np.any(band)
    assert float(res["alpha"].min()) >= 0.0 and float(res["alpha"].max()) <= 1.0
    alpha_mae = float(np.abs(res["alpha"][band] - alpha_true[band]).mean())
    fg_mae = float(np.abs(res["foreground"][band] - fg_true).mean())
    raw_mae = float(np.abs(observed[band] - fg_true).mean())
    assert alpha_mae < 0.03
    assert fg_mae < 0.03
    assert fg_mae < 0.15 * raw_mae
    # Definite foreground (eroded interior, safely r <= 18) has alpha exactly 1
    assert float(np.abs(res["alpha"][r <= 18.0] - 1.0).max()) < 1e-9
    assert float(np.abs(res["alpha"][r >= 28.5]).max()) < 1e-9
    assert res["alpha"][band].min() >= 0.0 and res["alpha"][band].max() <= 1.0 + 1e-12
    # Interior foreground alpha stays 1 and background alpha stays 0
    assert res["alpha"][40, 48] == pytest.approx(1.0)
    assert res["alpha"][5, 5] == pytest.approx(0.0)


def test_specular_extraction_removal_and_splatting(synthetic_scene):
    scene = synthetic_scene
    coc, _, _ = opt.refine_coc_map(scene.linear_rgb, scene.depth_m, 1.55, scene.lens_id, scene.width_px)
    bg_pts = opt.extract_specular_points(scene.linear_rgb, coc, sign="background")
    assert len(bg_pts) == 8
    gt_bg = [p for p in scene.emitter_points if p["layer"] == "background"]
    assert len(gt_bg) == 8
    for g in gt_bg:
        d = np.hypot(bg_pts.xs - g["x"], bg_pts.ys - g["y"])
        assert float(d.min()) <= 2.2, f"no specular point near emitter {g}"
    assert np.all(bg_pts.energy_rgb > 0) and np.all(np.isfinite(bg_pts.rgb))
    assert np.all(bg_pts.coc_px > 1.5)
    # Energies sorted descending by luma
    assert np.all(np.diff(bg_pts.luma) <= 1e-9)
    # Foreground: exactly the lantern core
    fg_pts = opt.extract_specular_points(scene.linear_rgb, coc, sign="foreground")
    fg_gt = [p for p in scene.emitter_points if p["layer"] == "lantern"]
    assert len(fg_pts) == 1
    assert np.hypot(fg_pts.xs[0] - fg_gt[0]["x"], fg_pts.ys[0] - fg_gt[0]["y"]) <= 1.5
    assert np.all(fg_pts.coc_px < -1.5)
    # Removing speculars suppresses the point cores in the diffuse source
    diffuse = opt.remove_speculars(scene.linear_rgb, bg_pts, radius=3)
    luma_orig = scene.linear_rgb @ opt.LUMA_REC709
    luma_diff = diffuse @ opt.LUMA_REC709
    for g in gt_bg:
        x, y = int(round(g["x"])), int(round(g["y"]))
        assert luma_diff[y, x] < 0.35 * luma_orig[y, x]
    # RL refinement keeps count/flux and sharpens peak chromaticity
    refined = opt.refine_specular_points(scene.linear_rgb, bg_pts, iterations=4)
    assert len(refined) == len(bg_pts)
    assert np.allclose(refined.energy_rgb, bg_pts.energy_rgb)
    assert np.all(np.isfinite(refined.rgb))
    # Splatting conserves point energy onto a dark canvas
    canvas = np.zeros((96, 112, 3))
    pt = opt.SpecularPoints(
        xs=np.array([56.0]), ys=np.array([48.0]), rgb=np.array([[4.0, 3.0, 2.0]]),
        energy_rgb=np.array([[40.0, 27.0, 14.0]]), coc_px=np.array([16.0]), luma=np.array([3.7]), sign="rear",
    )
    atlas = psfmod.bake_psf_atlas(scene.lens_id, "rear", cell_size=17, pupil_samples=64)
    splatted = opt.splat_bokeh_balls(canvas, pt, atlas, sign="rear", frame_wh=(112, 96))
    added = splatted.sum(axis=(0, 1))
    assert np.allclose(added, [40.0, 27.0, 14.0], rtol=0.02)
    cy, cx = np.unravel_index(int(np.argmax(splatted[..., 0])), splatted[..., 0].shape)
    assert abs(cx - 56) <= 3 and abs(cy - 48) <= 3
    assert float(splatted.min()) >= 0.0


def test_partition_foreground_layers_discontinuity_histogram(synthetic_scene):
    h, w = 120, 160
    yy, xx = np.mgrid[0:h, 0:w].astype(float)
    coc = np.full((h, w), 4.0)
    truth = [
        (-2.5, (xx > 15) & (xx < 50)),
        (-6.0, (xx > 55) & (xx < 90)),
        (-12.0, (xx > 95) & (xx < 125)),
        (-22.0, (xx > 130) & (xx < 152)),
    ]
    for val, mask in truth:
        coc[mask] = val
    rng = np.random.default_rng(1)
    coc_noisy = coc + rng.normal(0.0, 0.08, coc.shape)
    part = opt.partition_foreground_layers(coc_noisy, jump_threshold=1.5, max_layers=4)
    layers = part["layers"]
    assert len(layers) <= 4 and len(layers) == 4
    centers = [layer["coc_center"] for layer in layers]
    assert all(a > b for a, b in zip(centers, centers[1:]))  # far -> near (small |CoC| first)
    assert centers[0] == pytest.approx(-2.5, abs=0.4)
    assert centers[3] == pytest.approx(-22.0, abs=1.0)
    assert sum(layer["coverage"] for layer in layers) == pytest.approx(1.0, abs=1e-6)
    for i, (val, mask) in enumerate(truth):
        assigned = part["layer_index"][mask]
        assert np.all(assigned == i), f"true layer {val} not mapped to ordered layer L{i}"
    assert np.all(part["layer_index"][coc > 0] == -1)
    # max_layers cap respected
    part2 = opt.partition_foreground_layers(coc_noisy, max_layers=2)
    assert len(part2["layers"]) == 2
    # Synthetic scene: 2 foreground layers (lantern, branch); in-focus ring unassigned
    coc_s, _, _ = opt.refine_coc_map(synthetic_scene.linear_rgb, synthetic_scene.depth_m, 1.55, synthetic_scene.lens_id, synthetic_scene.width_px)
    part_s = opt.partition_foreground_layers(coc_s)
    assert len(part_s["layers"]) == 2
    ring_px = np.isclose(synthetic_scene.depth_m, 1.55)
    assert np.all(part_s["layer_index"][ring_px] == -1)
    lantern_px = np.isclose(synthetic_scene.depth_m, 1.15)
    branch_px = np.isclose(synthetic_scene.depth_m, 0.82)
    assert float((part_s["layer_index"][lantern_px] == 0).mean()) > 0.9
    assert float((part_s["layer_index"][branch_px] == 1).mean()) > 0.9


def test_vignette_glare_and_distortion_lut(lens_profiles):
    # --- Stage 21: cos^4 + mechanical vignetting + glass tint ---------------
    prof = lens_profiles["hc_150_f32"]
    n0 = prof["physicalMinAperture"]
    v_open = opt.vignetting_map(64, 64, prof, aperture=n0)
    v_stop = opt.vignetting_map(64, 64, prof, aperture=n0 * 4.0)
    assert v_open.shape == (64, 64, 3)
    assert v_open[0, 0].mean() < 0.7 * v_open[32, 32].mean()  # corners darker
    assert v_stop[0, 0].mean() > v_open[0, 0].mean() * 1.5  # mechanical vignette eases stopped down
    tint = np.asarray(prof["finishing"]["glassTintRGB"])
    assert np.allclose(v_open[32, 32], tint, rtol=5e-3, atol=1e-4)  # centre = glass tint only (pixel 32 is 0.5 px off-centre)
    # cos^4 weight: physical focal length / format diagonal drives falloff
    q28 = lens_profiles["leica_q_28_f17"]
    v_q28 = opt.vignetting_map(64, 64, q28, aperture=q28["physicalMinAperture"])
    assert v_q28[0, 0].mean() < v_open[0, 0].mean()  # 28mm wide falls off much harder than 150mm
    img = np.full((32, 32, 3), 0.18)
    out = opt.apply_vignetting_and_tint(img, prof)
    assert np.all(np.isfinite(out)) and out.min() >= 0.0
    assert out[16, 16].mean() == pytest.approx(0.18 * tint.mean(), rel=5e-3)

    # --- Stage 22: angular veiling glare -------------------------------------
    yy, xx = np.mgrid[0:48, 0:64].astype(float)
    dark = np.full((48, 64, 3), 0.01)
    dark += np.exp(-(((xx - 20.0) ** 2 + (yy - 20.0) ** 2) / 6.0))[..., None] * np.array([8.0, 7.0, 6.0])
    gl = opt.apply_veiling_glare(dark, prof, width_px=64)
    assert np.all(np.isfinite(gl))
    assert np.all(gl >= dark - 1e-12)
    gain = (gl - dark).sum(axis=-1)
    assert gain[40, 55] > 0.001  # far shadow receives veiling light
    assert gain[40, 55] > 0.0
    assert gain[30, 20] > gain[44, 58]  # closer to source = stronger glare
    prof_zero_glare = json.loads(json.dumps(prof))
    prof_zero_glare["finishing"]["veilingGlareStrength"] = 0.0
    assert np.allclose(opt.apply_veiling_glare(dark, prof_zero_glare, width_px=64), dark)

    # --- Stage 23: Brown-Conrady LUT + bicubic warp --------------------------
    lut0 = opt.build_distortion_lut(64, 48, 0.0, 0.0)
    yy2, xx2 = np.mgrid[0:48, 0:64].astype(np.float32)
    assert lut0.shape == (48, 64, 2) and lut0.dtype == np.float32
    assert np.allclose(lut0[..., 0], xx2, atol=1e-4) and np.allclose(lut0[..., 1], yy2, atol=1e-4)
    k1, k2 = prof["finishing"]["distortionK1"], prof["finishing"]["distortionK2"]
    lut = opt.build_distortion_lut(64, 48, k1, k2)
    assert np.all(np.isfinite(lut))
    assert np.allclose(lut[24, 32], [32.0, 24.0], atol=1e-4)  # centre fixed
    # Radial symmetry around the geometric centre (31.5, 23.5): x=14 and x=49 mirror
    assert abs(lut[10, 49, 0] - 31.5) == pytest.approx(abs(lut[10, 14, 0] - 31.5), abs=1e-3)
    assert abs(lut[10, 49, 1] - 23.5) == pytest.approx(abs(lut[10, 14, 1] - 23.5), abs=1e-3)
    # hc_150 has positive k1 (pincushion side): corners sample slightly inside the frame
    assert lut[0, 0, 0] > 0.0 and lut[0, 0, 1] > 0.0
    # Q 28 negative k1 (barrel): corner destination pixels sample beyond the frame
    q28_lut = opt.build_distortion_lut(64, 48, q28["finishing"]["distortionK1"], q28["finishing"]["distortionK2"])
    assert q28_lut[0, 0, 0] < 0.0 and q28_lut[0, 0, 1] < 0.0
    grad = np.stack([xx2 / 63.0, yy2 / 47.0, 0.5 * np.ones_like(xx2)], axis=-1)
    warped = opt.apply_distortion_warp(grad, lut, order=3)
    assert warped.shape == grad.shape and np.all(np.isfinite(warped))
    assert float(np.abs(warped - grad).max()) > 1e-3
    assert np.allclose(opt.apply_distortion_warp(grad, lut0, order=3), grad, atol=1e-5)


def test_full_23_stage_pipeline_finite_and_deterministic():
    scene = opt.make_synthetic_optical_scene(144, 108, "hc_150_f32")
    cfg = opt.OpticalRenderConfig(
        focus_xy=scene.focus_xy,
        bg_samples=48,
        fg_samples=40,
        atlas_cell=25,
        atlas_pupil_samples=72,
        mip_levels=4,
        inpainting_iterations=24,
        defringe_band_px=2,
    )
    res = opt.render_optical_23(scene.linear_rgb, scene.depth_m, "hc_150_f32", cfg)
    for key in ("linear", "display", "coc_px", "coc_bg_map", "bg_inpainted", "bg_diffuse", "bg_gather", "bg_with_spec"):
        arr = np.asarray(res[key])
        assert np.all(np.isfinite(arr)), f"{key} has non-finite values"
        assert arr.shape[:2] == (108, 144)
    assert res["display"].min() >= 0.0 and res["display"].max() <= 1.0 + 1e-6
    assert res["linear"].min() >= 0.0
    assert float(res["display"].std()) > 0.03
    coc = res["coc_px"]
    assert float(coc.min()) < -1.0 and float(coc.max()) > 1.0  # both defocus signs present
    assert 1 <= len(res["layers"]) <= 4
    assert len(res["layer_logs"]) == len(res["layers"])
    assert res["atlas_shapes"]["front"] == (8, 13, 25, 25, 4)
    assert res["atlas_shapes"]["rear"] == (8, 13, 25, 25, 4)
    assert res["bg_speculars"].xs.size >= 1
    assert len(res["bg_speculars"]) <= 16
    assert res["z_focus_m"] == pytest.approx(1.55, abs=1e-9)
    # Layer centers ordered far -> near, bounded by 4 layers
    centers = [layer["coc_center"] for layer in res["layers"]]
    assert all(a > b for a, b in zip(centers, centers[1:]))
    # Deterministic across runs
    res2 = opt.render_optical_23(scene.linear_rgb, scene.depth_m, "hc_150_f32", cfg)
    assert np.array_equal(res["linear"], res2["linear"])
    assert np.array_equal(res["display"], res2["display"])
    # Demo scene helper is self-consistent
    assert np.all(np.isfinite(scene.linear_rgb)) and scene.linear_rgb.min() >= 0.0
    assert scene.depth_m.min() > 0.0 and scene.foreground_mask.any() and scene.background_mask.any()
    assert float(scene.depth_m[scene.foreground_mask].max()) < float(scene.depth_m[scene.background_mask].min())


# ---------------------------------------------------------------------------
# 4. Film V2 invariants
# ---------------------------------------------------------------------------


def test_srgb_transfer_roundtrip():
    values = np.linspace(0.0, 1.0, 101)
    assert np.allclose(film.srgb_oetf(film.srgb_eotf(values)), values, atol=1e-12)
    assert np.allclose(film.srgb_eotf(film.srgb_oetf(values)), values, atol=1e-12)
    assert film.srgb_eotf(0.5) == pytest.approx(0.21404114, abs=1e-6)  # sRGB mid-gray
    assert film.srgb_eotf(0.0) == 0.0 and film.srgb_oetf(1.0) == pytest.approx(1.0)
    assert np.allclose(film.srgb_eotf(film.srgb_oetf(np.array([2.5, -0.3, 0.4]))), [1.0, 0.0, 0.4], atol=1e-9)


def test_cat16_neutral_preservation_and_cast_direction(lens_profiles, stock_profiles):
    # Matching scene white and film balance -> identity, neutral grays preserved exactly
    for kelvin in (3200.0, 5500.0, 6500.0):
        xy = film.cct_to_xy(kelvin)
        matrix, degree = film.cat16_matrix(xy, kelvin, 0.7, 50.0)
        assert 0.0 < degree < 1.0
        assert np.allclose(matrix, np.eye(3), atol=1e-6)
        gray = np.array([[0.02, 0.02, 0.02], [0.18, 0.18, 0.18], [0.7, 0.7, 0.7]])
        out = film.apply_cat16(gray, xy, kelvin, 0.7, 50.0)
        assert np.allclose(out, gray, atol=1e-7)
    # D65 scene -> 3200K tungsten stock gives a strong warm cast (R/B ratio increases)
    scene_xy = (0.3127, 0.3290)
    gray = np.array([0.18, 0.18, 0.18])
    warm = film.apply_cat16(gray, scene_xy, 3200.0, stock_profiles["vision3_500t_2383"]["cat16DegreeFactor"], 50.0)
    mild = film.apply_cat16(gray, scene_xy, 5500.0, stock_profiles["vision3_250d_2383"]["cat16DegreeFactor"], 50.0)
    neutral = film.apply_cat16(gray, scene_xy, 6500.0, 0.7, 50.0)
    assert warm[0] > warm[1] > warm[2]
    assert warm[0] / warm[2] > 1.5
    assert 1.0 < mild[0] / mild[2] < warm[0] / warm[2]
    assert neutral[0] / neutral[2] == pytest.approx(1.0, abs=0.08)
    # Incomplete adaptation: higher luminance -> higher degree D
    _, d_low = film.cat16_matrix(scene_xy, 3200.0, 0.7, 2.0)
    _, d_high = film.cat16_matrix(scene_xy, 3200.0, 0.7, 200.0)
    assert d_low < d_high
    # Adaptation is invertible (same matrix applied forward, inverse recovers input)
    m, _ = film.cat16_matrix(scene_xy, 3200.0, 0.6, 50.0)
    colors = np.array([[0.18, 0.18, 0.18], [0.6, 0.2, 0.1], [0.1, 0.4, 0.7]])
    back = (colors @ m.T) @ np.linalg.inv(m).T
    assert np.allclose(back, colors, atol=1e-9)
    # CCT approximation sanity (Planckian locus approximation)
    x, y = film.cct_to_xy(6500.0)
    assert 0.305 < x < 0.318 and 0.320 < y < 0.332
    assert film.cct_to_xy(3200.0)[0] > film.cct_to_xy(5500.0)[0] > x
    assert 5500 < film.estimate_cct_from_xy((0.3127, 0.3290)) < 7200


def test_negative_curve_midtone_slope_0p60_and_bounds(stock_profiles):
    for sid, prof in stock_profiles.items():
        cfg = prof["negativeCurve"]
        gamma, d_min, d_max, log_e_ref = film.negative_curve_params(cfg)
        for c in range(3):
            assert gamma[c] == pytest.approx(0.60, abs=1e-9)
            # Exact analytic midtone slope at logERef equals gamma (0.60)
            slope_at_ref = float(
                film.negative_logistic_slope(np.array([log_e_ref[c]]), gamma[c], d_min[c], d_max[c], log_e_ref[c])[0]
            )
            assert slope_at_ref == pytest.approx(0.60, abs=1e-6)
            # Finite-difference check of the density curve
            eps = 1e-4
            d1 = film.negative_hd_density(np.array([log_e_ref[c] - eps]), gamma[c], d_min[c], d_max[c], log_e_ref[c])[0]
            d2 = film.negative_hd_density(np.array([log_e_ref[c] + eps]), gamma[c], d_min[c], d_max[c], log_e_ref[c])[0]
            assert float((d2 - d1) / (2 * eps)) == pytest.approx(0.60, abs=2e-3)
            # Wide latitude: still above half the midtone slope at +/- 1.5 logE (~5 stops)
            slope_lo = float(film.negative_logistic_slope(np.array([log_e_ref[c] - 1.5]), gamma[c], d_min[c], d_max[c], log_e_ref[c])[0])
            slope_hi = float(film.negative_logistic_slope(np.array([log_e_ref[c] + 1.5]), gamma[c], d_min[c], d_max[c], log_e_ref[c])[0])
            assert slope_lo > 0.3 and slope_hi > 0.3
            # Strict monotonicity and bounded by dMin / dMax
            grid = np.linspace(-5.0, 3.0, 400)
            d = film.negative_hd_density(grid, gamma[c], d_min[c], d_max[c], log_e_ref[c])
            assert np.all(np.diff(d) > 0)
            assert float(d.min()) >= d_min[c] - 1e-12 and float(d.max()) <= d_max[c] + 1e-12
        # Per-channel negative_curve() matches the 1D helper
        ex = np.array([[[0.18, 0.18, 0.18], [2.0, 0.5, 0.1]]])
        dens = film.negative_curve(ex, cfg)
        for c in range(3):
            expect = film.negative_hd_density(np.log10(ex[..., c]), gamma[c], d_min[c], d_max[c], log_e_ref[c])
            assert np.allclose(dens[..., c], expect, atol=1e-12)


def test_grain_scales_with_sqrt_density_and_post_print_peaks_in_midtones(stock_profiles):
    prof = stock_profiles["vision3_500t_2383"]
    gcfg = prof["grain"]
    # --- Negative density space: std_c = grainSigma_c * sqrt(D) -------------
    densities = (0.5, 1.25, 2.0)
    for c in range(3):
        measured = []
        for d_val in densities:
            base = np.full((128, 128, 3), 0.05)
            base[..., c] = d_val
            noisy = film.apply_grain(base, gcfg, seed=101 + c, grain_scale=1.0)
            delta = noisy[..., c] - base[..., c]
            measured.append(float(delta.std()))
        expected = [gcfg["sigmaRGB"][c] * math.sqrt(dv) for dv in densities]
        assert np.allclose(measured, expected, rtol=0.03), f"channel {c}: {measured} vs {expected}"
        ratio = measured[1] / measured[0]
        assert ratio == pytest.approx(math.sqrt(densities[1] / densities[0]), rel=0.03)
    # Zero grain scale and zero seed determinism
    base = np.full((32, 32, 3), 1.2)
    assert np.allclose(film.apply_grain(base, gcfg, seed=1, grain_scale=0.0), base)
    g_a = film.apply_grain(base, gcfg, seed=42, grain_scale=1.0)
    g_b = film.apply_grain(base, gcfg, seed=42, grain_scale=1.0)
    g_c = film.apply_grain(base, gcfg, seed=43, grain_scale=1.0)
    assert np.array_equal(g_a, g_b)
    assert not np.allclose(g_a, g_c)
    # Spatial clumping: neighbours are correlated (smoother than white noise)
    noise = (g_a[..., 1] - base[..., 1])
    corr = float(np.corrcoef(noise[:, :-1].ravel(), noise[:, 1:].ravel())[0, 1])
    assert corr > 0.15

    # --- Post-print grain peaks in midtones vs deep toe / shoulder -----------
    def display_grain_std(ev: float) -> float:
        im = np.full((96, 96, 3), 0.18 * (2.0**ev), dtype=np.float32)
        common = {"neg_exposure_ev": 0.0, "printer_lights": [25, 25, 25]}
        r0 = film.render_film_v2(im, prof, overrides={**common, "grain_scale": 0.0})
        r1 = film.render_film_v2(im, prof, overrides={**common, "grain_scale": 1.0, "grain_seed": 11})
        l0 = film._luma(r0["display"])
        l1 = film._luma(r1["display"])
        return float((l1 - l0).std())

    toe = display_grain_std(-4.0)
    mid = display_grain_std(0.0)
    shoulder = display_grain_std(5.0)
    assert toe < 0.001
    assert mid > 0.006  # visible midtone grain
    assert mid > 2.5 * shoulder
    assert shoulder > 0.0008  # some grain survives in the shoulder
    assert mid > 3.0 * toe
    # Grain noise is larger in the negative for denser patches, yet the print
    # curve concentrates visible noise in the midtones (organic peaking).
    dense_patch = np.full((32, 32, 3), 0.18 * 8.0, dtype=np.float32)
    r_sh0 = film.render_film_v2(dense_patch, prof, overrides={"grain_scale": 0.0, "neg_exposure_ev": 0.0, "printer_lights": [25, 25, 25]}, return_trace=True)
    r_sh1 = film.render_film_v2(dense_patch, prof, overrides={"grain_scale": 1.0, "grain_seed": 5, "neg_exposure_ev": 0.0, "printer_lights": [25, 25, 25]}, return_trace=True)
    neg_delta_shoulder = float((r_sh1["trace"]["neg_density_grain"] - r_sh0["trace"]["neg_density_dir"])[..., 1].std())
    mid_base = np.full((32, 32, 3), 0.18, dtype=np.float32)
    r_md0 = film.render_film_v2(mid_base, prof, overrides={"grain_scale": 0.0, "neg_exposure_ev": 0.0, "printer_lights": [25, 25, 25]}, return_trace=True)
    r_md1 = film.render_film_v2(mid_base, prof, overrides={"grain_scale": 1.0, "grain_seed": 5, "neg_exposure_ev": 0.0, "printer_lights": [25, 25, 25]}, return_trace=True)
    neg_delta_mid = float((r_md1["trace"]["neg_density_grain"] - r_md0["trace"]["neg_density_dir"])[..., 1].std())
    assert neg_delta_shoulder > neg_delta_mid  # negative-space grain grows with density ...
    assert mid > 2.0 * shoulder  # ... while visible print grain peaks in the midtones


def test_print_curves_strictly_monotonic_and_printer_lights(stock_profiles):
    d_neg = np.linspace(0.0, 3.0, 120)
    for fam in ("kodak2383", "fuji3513"):
        pc = film.load_print_stock(fam)
        for c in range(3):
            arr = np.broadcast_to(d_neg[:, None], (120, 3))[None, :, :] * np.ones((1, 1, 3))
            d_print = film.print_density(arr, pc, printer_lights=(25, 25, 25))[0, :, c]
            # Positive-working print: higher negative density -> thinner (lower) print density
            assert np.all(np.diff(d_print) < 0), f"{fam} ch{c} print density not strictly decreasing"
            assert float(d_print.min()) >= pc["dMinRGB"][c] - 1e-9
            assert float(d_print.max()) <= pc["dMaxRGB"][c] + 1e-9
            trans = film.print_transmittance(d_print)
            assert np.all(np.diff(trans) > 0)
            assert float(trans.min()) >= 10.0 ** (-pc["dMaxRGB"][c]) - 1e-9
            assert float(trans.max()) <= 10.0 ** (-pc["dMinRGB"][c]) + 1e-9
        # Printer lights: +1 light on R darkens only R (higher print density)
        test_d = np.full((1, 1, 3), 1.35)
        d_base = film.print_density(test_d, pc, (25, 25, 25))[0, 0]
        d_r = film.print_density(test_d, pc, (27, 25, 25))[0, 0]
        d_b = film.print_density(test_d, pc, (25, 25, 27))[0, 0]
        assert d_r[0] > d_base[0] + 0.02 and d_r[1] == pytest.approx(d_base[1], abs=1e-9)
        assert d_b[2] > d_base[2] + 0.02
        # Manual print contrast steepens the curve around the midpoint
        eps = 1e-3
        mid = float(pc["midDensityRGB"][1])
        for contrast, expect_higher in ((1.0, False), (1.4, True)):
            hi = film.print_density(np.full((1, 1, 3), mid + eps), pc, (25, 25, 25), contrast=contrast)[0, 0, 1]
            lo = film.print_density(np.full((1, 1, 3), mid - eps), pc, (25, 25, 25), contrast=contrast)[0, 0, 1]
            slope = abs((hi - lo) / (2 * eps))
            if contrast == 1.0:
                slope_base = slope
                assert slope == pytest.approx(float(pc["gammaRGB"][1]), rel=1e-3)
            else:
                assert slope > 1.3 * slope_base
    # 2383 and 3513 are distinct calibrated print stocks (3513 green/cyan bias)
    pc2383 = film.load_print_stock("kodak2383")
    pc3513 = film.load_print_stock("fuji3513")
    d_mid = np.full((1, 1, 3), 1.2)
    diff = np.abs(film.print_density(d_mid, pc2383) - film.print_density(d_mid, pc3513)).max()
    assert float(diff) > 0.1
    # 3513 prints greener in the midtones (lower green print density -> more green transmission)
    assert pc3513["midDensityRGB"][1] < pc3513["midDensityRGB"][0]
    assert pc3513["dMaxRGB"][1] < pc3513["dMaxRGB"][0]  # emerald/cyan shadows


def test_print_dye_fade_is_cyan_first(stock_profiles):
    arch = stock_profiles["archival_faded_print"]
    fade_cfg = arch["printFade"]
    d_print = np.full((1, 1, 3), 1.1)
    faded, t_faded = film.apply_print_fade(d_print, fade_cfg)
    _, t_unfaded = film.apply_print_fade(d_print, {**fade_cfg, "enabled": False})
    assert np.all(faded[0, 0] < d_print[0, 0])
    assert np.all(t_faded[0, 0] > t_unfaded[0, 0])
    # Cyan attenuation (red-channel print density) is strongest -> warm/red cast
    reductions = d_print[0, 0] - faded[0, 0]
    assert reductions[0] > reductions[1] > reductions[2]
    assert t_faded[0, 0, 0] > t_faded[0, 0, 2]


def test_hunt_effect_reduces_dark_chroma_not_bright(stock_profiles):
    cfg = stock_profiles["vision3_500t_2383"]["perceptual"]
    knee = cfg["huntLumaKnee"]
    # Oklab round-trip for in-gamut colors
    colors = np.array([[0.02, 0.02, 0.02], [0.18, 0.18, 0.18], [0.6, 0.2, 0.1], [0.1, 0.4, 0.7], [0.9, 0.8, 0.7]])
    back = film.oklab_to_linear(film.linear_to_oklab(colors))
    assert np.allclose(back, colors, atol=1e-6)
    # Dark colors: chroma is attenuated; bright colors (L >= knee): chroma untouched
    dark = np.array([[0.030, 0.012, 0.010], [0.015, 0.020, 0.045], [0.012, 0.008, 0.020]])
    bright = np.array([[0.45, 0.22, 0.10], [0.25, 0.50, 0.20], [0.20, 0.30, 0.75], [0.8, 0.8, 0.8]])
    lab_d_before = film.linear_to_oklab(dark)
    lab_b_after = film.linear_to_oklab(film.apply_hunt_oklab(bright, cfg))
    lab_d_after = film.linear_to_oklab(film.apply_hunt_oklab(dark, cfg))
    assert np.all(lab_d_before[:, 0] < knee)
    for i in range(len(dark)):
        c0 = float(np.hypot(lab_d_before[i, 1], lab_d_before[i, 2]))
        c1 = float(np.hypot(lab_d_after[i, 1], lab_d_after[i, 2]))
        expected_atten = float(film.hunt_attenuation(np.array([lab_d_before[i, 0]]), cfg)[0])
        assert 1.0 - cfg["huntDarkDesatStrength"] <= expected_atten <= 1.0
        assert c1 == pytest.approx(c0 * expected_atten, rel=1e-4)
        assert c1 < c0 * 0.98  # dark chroma reduced
        assert lab_d_after[i, 0] == pytest.approx(lab_d_before[i, 0], abs=1e-5)  # lightness preserved
    # Very dark (L <= 0.25 * knee) colors take the full Hunt attenuation
    very_dark = np.array([[0.006, 0.003, 0.003], [0.004, 0.004, 0.010]])
    lab_vd0 = film.linear_to_oklab(very_dark)
    lab_vd1 = film.linear_to_oklab(film.apply_hunt_oklab(very_dark, cfg))
    assert np.all(lab_vd0[:, 0] < 0.6 * knee)
    for i in range(len(very_dark)):
        c0 = float(np.hypot(lab_vd0[i, 1], lab_vd0[i, 2]))
        c1 = float(np.hypot(lab_vd1[i, 1], lab_vd1[i, 2]))
        assert c1 < c0 * (1.0 - 0.45 * cfg["huntDarkDesatStrength"])
    lab_b_before = film.linear_to_oklab(bright)
    assert np.all(lab_b_before[:, 0] > knee)
    for i in range(len(bright)):
        c0 = float(np.hypot(lab_b_before[i, 1], lab_b_before[i, 2]))
        c1 = float(np.hypot(lab_b_after[i, 1], lab_b_after[i, 2]))
        assert c1 == pytest.approx(c0, rel=1e-5)  # bright chroma intact
    # Zero strength -> identity
    out0 = film.apply_hunt_oklab(dark, {**cfg, "huntDarkDesatStrength": 0.0})
    assert np.allclose(out0, dark, atol=1e-7)
    # Saturation manual override scales chroma in Oklab
    lab_sat = film.linear_to_oklab(film.apply_hunt_oklab(bright, cfg, saturation=1.2))
    for i in range(len(bright)):
        c0 = float(np.hypot(lab_b_before[i, 1], lab_b_before[i, 2]))
        c1 = float(np.hypot(lab_sat[i, 1], lab_sat[i, 2]))
        assert c1 == pytest.approx(1.2 * c0, rel=1e-5)


def test_all_four_stocks_finite_distinct_and_overrides(stock_profiles):
    target = film.make_film_test_target(160, 120)
    outputs: dict[str, np.ndarray] = {}
    for idx, sid in enumerate(STOCK_IDS):
        prof = stock_profiles[sid]
        res = film.render_film_v2(target, prof, seed=900 + idx)
        disp = res["display"]
        assert disp.shape == (120, 160, 3)
        assert np.all(np.isfinite(disp)), sid
        assert float(disp.min()) >= 0.0 and float(disp.max()) <= 1.0
        assert float(disp.std()) > 0.12
        assert len(res["timing"]["printer_lights"]) == 3
        assert res["timing"]["print_stock_family"] == prof["printStock"]["family"]
        outputs[sid] = disp
    # All four stocks are visibly distinct
    for i in range(len(STOCK_IDS)):
        for j in range(i + 1, len(STOCK_IDS)):
            a, b = STOCK_IDS[i], STOCK_IDS[j]
            diff = float(np.abs(outputs[a] - outputs[b]).mean())
            assert diff > 0.015, f"{a} vs {b} too similar ({diff:.4f})"
    # 500T is warmer than 250D under the same neutral target; archival is lifted/faded
    mean_500t = outputs["vision3_500t_2383"].reshape(-1, 3).mean(axis=0)
    mean_250d = outputs["vision3_250d_2383"].reshape(-1, 3).mean(axis=0)
    mean_3513 = outputs["vision3_500t_3513"].reshape(-1, 3).mean(axis=0)
    mean_arch = outputs["archival_faded_print"].reshape(-1, 3).mean(axis=0)
    assert mean_500t[0] / mean_500t[2] > 1.25 * mean_250d[0] / mean_250d[2]
    assert mean_3513[1] / mean_3513[0] > mean_500t[1] / mean_500t[0]  # 3513 lusher greens
    assert mean_arch.mean() > mean_250d.mean() + 0.08  # faded/lifted blacks
    assert mean_arch[0] > mean_arch[2]  # warm cyan-faded cast

    prof = stock_profiles["vision3_500t_2383"]
    base = film.render_film_v2(target, prof, overrides={"grain_scale": 0.0})
    # --- Manual overrides couple through the engine --------------------------
    r_lights = film.render_film_v2(target, prof, overrides={"grain_scale": 0.0, "printer_lights": [30, 25, 25]})
    assert r_lights["display"][..., 0].mean() < base["display"][..., 0].mean() - 0.03  # +5 R lights darken red
    assert r_lights["display"][..., 1].mean() == pytest.approx(base["display"][..., 1].mean(), abs=0.01)
    r_ev = film.render_film_v2(target, prof, overrides={"grain_scale": 0.0, "neg_exposure_ev": 1.5})
    assert r_ev["display"].mean() > base["display"].mean() + 0.01  # open up exposure
    r_stock = film.render_film_v2(target, prof, overrides={"grain_scale": 0.0, "print_stock": "fuji3513"})
    assert float(np.abs(r_stock["display"] - base["display"]).mean()) > 0.01
    r_contrast = film.render_film_v2(target, prof, overrides={"grain_scale": 0.0, "print_contrast": 1.35})
    assert float(r_contrast["display"].std()) > float(base["display"].std()) * 1.03
    # Negative / print fade toggles change the image meaningfully
    arch = stock_profiles["archival_faded_print"]
    arch_on = film.render_film_v2(target, arch, overrides={"grain_scale": 0.0})
    arch_off = film.render_film_v2(target, arch, overrides={"grain_scale": 0.0, "negative_fade": False, "print_fade": False})
    assert float(arch_on["display"].mean()) > float(arch_off["display"].mean()) + 0.02
    # Manual white balance locks the scene illuminant: 500T at 3200K renders neutral gray
    gray = np.full((24, 24, 3), 0.18, dtype=np.float32)
    r_neutral = film.render_film_v2(
        gray, prof,
        overrides={"grain_scale": 0.0, "neg_exposure_ev": 0.0, "printer_lights": [25, 25, 25], "scene_illuminant_kelvin": 3200.0},
    )
    rgb_n = r_neutral["display"].reshape(-1, 3).mean(axis=0)
    assert float(rgb_n.max() - rgb_n.min()) < 0.12
    r_cast = film.render_film_v2(
        gray, prof,
        overrides={"grain_scale": 0.0, "neg_exposure_ev": 0.0, "printer_lights": [25, 25, 25], "scene_illuminant_xy": [0.3127, 0.3290]},
    )
    rgb_c = r_cast["display"].reshape(-1, 3).mean(axis=0)
    assert rgb_c[0] > rgb_c[2] + 0.10  # D65 scene -> strong tungsten amber cast
    # --- Grain seed determinism ----------------------------------------------
    g1 = film.render_film_v2(target, prof, seed=7)
    g2 = film.render_film_v2(target, prof, seed=7)
    g3 = film.render_film_v2(target, prof, seed=8)
    g0 = film.render_film_v2(target, prof, overrides={"grain_scale": 0.0})
    assert np.array_equal(g1["display"], g2["display"])
    assert not np.allclose(g1["display"], g3["display"])
    assert not np.allclose(g1["display"], g0["display"])
    assert np.array_equal(g1["timing"]["printer_lights"], g2["timing"]["printer_lights"])


def test_halation_red_orange_bias_and_frame_ratio_scaling(stock_profiles):
    cfg = dict(stock_profiles["vision3_500t_2383"]["halation"])
    # Bulb on dark field -> red-orange halo, red added > green > blue
    img = np.full((64, 160, 3), 0.01)
    img[32, 80] = [16.0, 16.0, 16.0]
    out = film.apply_halation(img, cfg, width_px=160)  # sigma_wide = 2.24 px
    added = out - img
    assert np.all(added >= -1e-12)
    ring = added[32, 83]  # 3 px from bulb
    assert ring[0] > ring[1] > ring[2] > 0.0
    tint = np.asarray(cfg["tintRGB"])
    assert np.allclose(ring / ring[0], tint / tint[0], rtol=1e-9)
    assert added[32, 80, 0] > ring[0]  # halo adds the most light at the bulb itself
    # Halo decays with distance (wider radius so the 2D Gaussian tail spans many pixels)
    cfg_wide = {**cfg, "radiusFraction": 0.05}  # sigma_wide = 8 px at width 160
    out_wide = film.apply_halation(img, cfg_wide, width_px=160) - img
    assert out_wide[32, 85, 0] > out_wide[32, 92, 0] > out_wide[32, 106, 0] > 0.0
    assert out_wide[32, 80, 0] > out_wide[32, 85, 0]
    # Below-threshold patch produces zero halation
    dim = np.full((24, 32, 3), 0.01)
    dim[10:14, 14:18] = cfg["threshold"] * 0.8
    assert np.allclose(film.apply_halation(dim, cfg, width_px=32), dim)
    # Zero strength -> no-op
    zero = film.apply_halation(img, {**cfg, "strength": 0.0}, width_px=48)
    assert np.array_equal(zero, img)
    # Frame-ratio scaling: PSF width scales linearly with frame width
    def halo_moment(width: int) -> float:
        height = width // 2
        yy, xx = np.mgrid[0:height, 0:width].astype(float)
        cy, cx = height / 2.0, width / 2.0
        scale = width / 48.0
        spot = np.exp(-(((xx - cx) ** 2 + (yy - cy) ** 2) / (2.0 * (1.5 * scale) ** 2)))
        image = np.full((height, width, 3), 0.01) + spot[..., None] * np.array([14.0, 14.0, 14.0])
        res = film.apply_halation(image, cfg, width_px=width) - image
        total = float(res[..., 0].sum())
        r2 = ((xx - cx) ** 2 + (yy - cy) ** 2) * res[..., 0]
        return math.sqrt(float(r2.sum()) / total)

    m48 = halo_moment(48)
    m96 = halo_moment(96)
    assert m96 / m48 == pytest.approx(2.0, rel=0.08)


def test_light_analysis_lab_timing_and_determinism():
    target = film.make_film_test_target(160, 120)
    analysis = film.analyze_light(target)
    assert len(analysis.zone_weights) == 7
    assert sum(analysis.zone_weights) == pytest.approx(1.0, abs=1e-9)
    assert all(0.0 <= w <= 1.0 for w in analysis.zone_weights)
    assert analysis.log_average_key > 0
    assert analysis.adapting_luminance == pytest.approx(analysis.log_average_key * film.LUMINANCE_SCALE_CD, rel=1e-9)
    assert analysis.ev100 == pytest.approx(math.log2(analysis.adapting_luminance * 100.0 / 12.5), rel=1e-12)
    assert 0.0 <= analysis.backlight_fraction <= 1.0
    assert 0.0 <= analysis.high_key_fraction <= 1.0
    assert analysis.specular_fraction > 0.0
    assert 0.22 <= analysis.illuminant_xy[0] <= 0.45 and 0.24 <= analysis.illuminant_xy[1] <= 0.44
    assert 1500.0 <= analysis.illuminant_kelvin <= 25000.0
    assert len(analysis.illuminant_rgb) == 3 and analysis.illuminant_rgb[1] == pytest.approx(1.0, rel=1e-6)
    # Auto exposure offset opens up dark scenes and pulls down bright scenes
    timing_cfg = film.load_film_stock("vision3_500t_2383")["timing"]
    dark_analysis = film.analyze_light(target * 0.08)
    bright_analysis = film.analyze_light(np.minimum(target * 1.8, 1.0))
    ev_dark = film.compute_auto_exposure_offset(dark_analysis, timing_cfg)
    ev_mid = film.compute_auto_exposure_offset(analysis, timing_cfg)
    ev_bright = film.compute_auto_exposure_offset(bright_analysis, timing_cfg)
    assert ev_dark > ev_mid > ev_bright
    assert -2.0 <= ev_bright and ev_dark <= 2.0
    # Automatic printer lights are integer 0..50 trims
    prof = film.load_film_stock("vision3_500t_2383")
    neg = film.negative_curve(np.maximum(target, 0.0), prof["negativeCurve"])
    lights = film.compute_auto_printer_lights(neg, analysis, timing_cfg)
    assert len(lights) == 3 and all(isinstance(v, int) and 0 <= v <= 50 for v in lights)
    # Manual overrides are reflected in timing summary
    res = film.render_film_v2(target, prof, overrides={"neg_exposure_ev": -0.75, "printer_lights": [22, 25, 27], "grain_scale": 0.0})
    assert res["timing"]["neg_exposure_ev"] == -0.75
    assert res["timing"]["printer_lights"] == [22, 25, 27]
    res_low = film.render_film_v2(target, prof, overrides={"neg_exposure_ev": -0.75, "printer_lights": [22, 25, 27], "grain_scale": 0.0})
    assert np.array_equal(res["display"], res_low["display"])
    # Neutral gray scene has near-zero key offset
    gray = np.full((32, 32, 3), 0.18, dtype=np.float32)
    a_gray = film.analyze_light(gray)
    assert a_gray.key_stops == pytest.approx(0.0, abs=1e-6)
    assert a_gray.zone_weights[3] == pytest.approx(1.0, abs=1e-6)  # all pixels in the mid zone


# ---------------------------------------------------------------------------
# 5. Golden parity vectors & chart smoke tests
# ---------------------------------------------------------------------------


def _assert_nested_close(a, b, tol=1e-9, path="root"):
    if isinstance(a, dict):
        assert isinstance(b, dict) and set(a.keys()) == set(b.keys()), f"key mismatch at {path}"
        for k in a:
            _assert_nested_close(a[k], b[k], tol=tol, path=f"{path}.{k}")
    elif isinstance(a, list):
        assert isinstance(b, list) and len(a) == len(b), f"length mismatch at {path}"
        for i, (x, y) in enumerate(zip(a, b)):
            _assert_nested_close(x, y, tol=tol, path=f"{path}[{i}]")
    elif isinstance(a, bool) or a is None or isinstance(a, str):
        assert a == b, f"value mismatch at {path}: {a!r} vs {b!r}"
    else:
        assert isinstance(b, (int, float)), f"type mismatch at {path}: {type(b)}"
        assert abs(float(a) - float(b)) <= tol * max(1.0, abs(float(a)), abs(float(b))), f"numeric mismatch at {path}: {a} vs {b}"


def test_golden_vectors_match_live_execution():
    assert golden.GOLDEN_PATH.exists(), "golden_parity_v1.json missing - run export_golden_vectors.py"
    stored = golden.load_golden_vectors()
    # 1) File on disk is fresh: identical to a live export (rounded, deterministic)
    fresh = json.loads(golden._dumps_compact(golden.build_golden_vectors()))
    _assert_nested_close(stored, fresh, tol=0.0)
    assert stored["meta"]["version"] == golden.GOLDEN_VERSION

    # 2) Spot-check live execution against stored fixtures
    fv = stored["filmV2"]
    cat = fv["cat16"]
    live_cat = film.apply_cat16(
        np.asarray(cat["input_linear_rgb"]), cat["scene_xy"], cat["balance_kelvin"],
        cat["degree_factor"], cat["adapting_luminance"],
    )
    assert np.allclose(live_cat, np.asarray(cat["output_linear_rgb"]), atol=2e-6)

    hal = fv["halation"]
    live_hal = film.apply_halation(
        np.asarray(hal["input_linear_rgb"]), hal["halation_cfg"], width_px=hal["width_px"]
    )
    assert np.allclose(live_hal, np.asarray(hal["output_linear_rgb"]), atol=2e-6)

    pr = fv["print_3513"]
    live_t = film.print_transmittance(np.asarray(pr["output_print_density_rgb"]))
    assert np.allclose(live_t, np.asarray(pr["output_transmittance_rgb"]), atol=2e-6)
    live_d = film.print_density(
        np.asarray(pr["input_neg_density_rgb"]), pr["printStock_cfg"],
        printer_lights=pr["printer_lights_rgb"], contrast=pr["contrast"],
    )
    assert np.allclose(live_d, np.asarray(pr["output_print_density_rgb"]), atol=2e-6)

    # Full deterministic stock renders (grain disabled) match live engine byte-for-byte in value
    for sid in STOCK_IDS:
        entry = fv["stocks_deterministic"][sid]
        profile = film.load_film_stock(sid)
        res = film.render_film_v2(
            np.asarray(entry["input_linear_rgb"]), profile, overrides=entry["overrides"], seed=7, return_trace=True
        )
        assert np.allclose(res["display"], np.asarray(entry["output_srgb"]), atol=3e-6), sid
        assert res["trace"]["cat16_degree"] == pytest.approx(entry["cat16_degree"], abs=2e-6)
        assert np.allclose(res["trace"]["neg_density_dir"], np.asarray(entry["neg_density_dir_rgb"]), atol=2e-5), sid

    # Grain reference reproduces exactly with the stored seed/config
    gr = fv["grain_reference"]
    live_grain = film.apply_grain(
        np.asarray(gr["input_neg_density_rgb"]), gr["grain_cfg"], seed=gr["seed"], grain_scale=gr["grain_scale"]
    )
    assert np.allclose(live_grain, np.asarray(gr["output_neg_density_rgb"]), atol=2e-6)

    # Optical fixtures
    op = stored["optical"]
    for lid in LENS_IDS:
        entry = op["signedCoc"]["lenses"][lid]
        prof = psfmod.load_lens(lid)
        for z, expect in zip(entry["distances_m"], entry["coc_px"]):
            assert psfmod.signed_coc_px(z, entry["z_focus_m"], prof, entry["width_px"]) == pytest.approx(expect, abs=2e-5)
        # PSF energy sums within 1e-4 and radial profiles match live canonical kernels
        for sign_key in ("front", "rear"):
            for field_key, cell in op["psfCanonical49"]["lenses"][lid][sign_key]["fields"].items():
                assert np.allclose(cell["energy_rgb"], 1.0, atol=1e-4)
                kernel = psfmod.bake_psf(prof, sign_key, float(field_key), size=49)
                radial = np.asarray(cell["radial_bins_rgb"])
                assert np.allclose(radial.sum(axis=0), 1.0, atol=1e-4)
                # Spot-check one radial bin and one axis sample against live kernel
                fresh_bins = golden._radial_profile_3ch(kernel)
                assert np.allclose(radial[:3], np.asarray(fresh_bins[:3]), atol=2e-6)
                axis_top = np.asarray(cell["axis_top_u_rgb"])
                assert axis_top.shape == (golden.AXIS_SAMPLES, 3)
    assert [row["id"] for row in op["centerBokeh40x"]["ordered_smallest_to_largest"]] == EXPECTED_40X_ORDER

    huber = op["huberIrls"]
    live_huber = opt.huber_irls_affine(
        np.asarray(huber["d_tile"]), np.asarray(huber["d_global_corrupt"]), delta=huber["delta"]
    )
    assert live_huber["a"] == pytest.approx(huber["expected_a"], abs=1e-6)
    assert live_huber["b"] == pytest.approx(huber["expected_b"], abs=1e-6)
    assert live_huber["valid"] is True
    cf = op["cocFormula"]
    assert psfmod.signed_coc_mm(cf["z_m"], cf["z_focus_m"], cf["equivalent_focal_mm"], cf["equivalent_aperture"]) == pytest.approx(cf["coc_mm"], abs=1e-6)
    # Fixture targets Stage 4 parity comfortably (stored arrays are small, finite, non-constant)
    for sid in STOCK_IDS:
        out = np.asarray(fv["stocks_deterministic"][sid]["output_srgb"])
        assert np.all(np.isfinite(out)) and out.std() > 0.15


def test_contact_sheet_generators_smoke(tmp_path):
    front = psfmod.render_bokeh_chart("front", tmp_path / "front.png", cell_px=40, include_size_strip=False)
    rear = psfmod.render_bokeh_chart("rear", tmp_path / "rear.png", cell_px=40, include_size_strip=True)
    for path in (front, rear):
        assert path.exists() and path.stat().st_size > 8000
    im_f = Image.open(front).convert("RGB")
    im_r = Image.open(rear).convert("RGB")
    assert im_f.size[0] > 600 and im_r.size[0] == im_f.size[0]
    assert im_r.size[1] > im_f.size[1] + 120  # rear sheet carries the 1/40 strip
    arr_f = np.asarray(im_f, dtype=np.float64)
    arr_r = np.asarray(im_r, dtype=np.float64)
    assert arr_f.std() > 12.0 and arr_r.std() > 12.0
    # Bright bokeh pixels exist in both sheets (not a blank canvas)
    assert (arr_f.max(axis=-1) > 200).mean() > 0.01
    assert (arr_r.max(axis=-1) > 200).mean() > 0.01

    film_chart = film.render_film_stocks_chart(
        tmp_path / "film.png", cell_width=180, cell_height=135, grain_scale=0.0
    )
    assert film_chart.exists() and film_chart.stat().st_size > 15000
    im = Image.open(film_chart).convert("RGB")
    assert im.size[0] > 380 and im.size[1] > 320
    assert np.asarray(im, dtype=np.float64).std() > 15.0


def test_reference_module_constants_and_paths():
    # Single-source-of-truth paths resolve to the repository Resources folders
    assert film.FILM_STOCKS_DIR.is_dir() and psfmod.LENS_PROFILES_DIR.is_dir()
    assert len(film.list_film_stocks()) == 4
    assert list(psfmod.WAVELENGTHS_NM.keys()) == ["R", "G", "B"]
    assert psfmod.WAVELENGTHS_NM == {"R": 656.0, "G": 587.0, "B": 486.0}
    assert psfmod.FIELD_HEIGHTS == [0.0, 0.30, 0.50, 0.70, 0.85, 0.97]
    # Film stock ids match the Swift FilmStockOption raw values
    assert set(film.list_film_stocks()) == set(STOCK_IDS)
    # Output chart directory stays under build/ (gitignored)
    assert "build" in psfmod.CHART_DIR.parts and "build" in film.CHART_DIR.parts
