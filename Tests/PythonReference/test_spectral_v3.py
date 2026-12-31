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
SRGB_TO_P3 = np.array(
    [
        [0.82246196564, 0.17753803436, 0.0],
        [0.03319419516, 0.96680580484, 0.0],
        [0.017082627101, 0.072397444167, 0.910519928732],
    ],
    dtype=np.float64,
)

# Zero-row-sum interlayer DIR coupler (R/G/B rows; diagonal -2c, neighbours +c).
_COUPLER_ROWS = ([-0.36, 0.18, 0.18], [0.18, -0.36, 0.18], [0.18, 0.18, -0.36])

PRIMARY_IDS = [
    "archival_faded_print",
    "cinestill_400d",
    "cinestill_800t",
    "fuji_acros_100",
    "fuji_astia_soft",
    "fuji_classic_chrome",
    "fuji_classic_neg",
    "fuji_pro_400h",
    "fuji_provia_100f",
    "fuji_reala_ace",
    "fuji_velvia_50",
    "ilford_hp5_400",
    "kodak_ektar_100",
    "kodak_gold_200",
    "kodak_portra_160",
    "kodak_portra_400",
    "kodak_portra_800",
    "kodak_trix_400",
    "kodak_ultramax_400",
    "kodak_vision3_50d_2383",
    "vision3_250d_2383",
    "vision3_500t_2383",
    "vision3_500t_3513",
]

def _stock(**overrides):
    base = dict(
        printStockName="Kodak 2383",
        monochrome=False,
        processType=0,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.62,
        negToeWidth=0.12,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.14,
        negDMax=2.55,
        negShoulderSoftness=1.0,
        couplerStrength=0.8,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.85,
        printMidTone=0.282,
        printDMin=0.045,
        printDMax=2.88,
        paperBlack=0.0,
        saturation=1.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.5,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.3, 0.07],
        grainSigma=0.02,
        grainScale=1.0,
        grainDyeCloudSize=1.6,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[1.0, 0.0, 0.0],
        specMatrixRow1=[0.0, 1.0, 0.0],
        specMatrixRow2=[0.0, 0.0, 1.0],
        hueShift=[0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        hueSat=[1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        satShadow=0.55,
        satMid=1.0,
        satHighlight=0.75,
        shadowTintAB=[0.0, 0.0],
        midTintAB=[0.0, 0.0],
        highTintAB=[0.0, 0.0],
    )
    base.update(overrides)
    return base


# Mirrors Sources/FilmEngine/SpectralV3/SpectralFilmV3Stocks.swift 1:1 (all 23 stocks explicit).
STOCKS = {
    "archival_faded_print": _stock(
        id="archival_faded_print",
        printStockName="Kodak 2383 (Faded)",
        monochrome=False,
        processType=0,
        evOffset=0.0,
        channelCrosstalk=0.09,
        negativeGamma=0.6,
        negToeWidth=0.13,
        negToeKnee=-1.3,
        negShoulderKnee=1.28,
        negDMin=0.16,
        negDMax=2.5,
        negShoulderSoftness=1.05,
        couplerStrength=0.75,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.8,
        printMidTone=0.3033,
        printDMin=0.06,
        printDMax=2.45,
        paperBlack=0.0,
        saturation=0.8,
        fadeLift=0.044,
        halationThreshold=1.0,
        halationStrength=0.38,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.34, 0.12],
        grainSigma=0.023,
        grainScale=1.1,
        grainDyeCloudSize=1.7,
        highlightDesatStart=0.54,
        highlightDesatStrength=0.46,
        whitePoint=0.96,
        specMatrixRow0=[0.98, 0.08, -0.06],
        specMatrixRow1=[-0.04, 0.97, 0.07],
        specMatrixRow2=[0.02, 0.08, 0.9],
        hueShift=[0.0, 0.01, -0.01, 0.0, 0.01, 0.0],
        hueSat=[0.85, 0.8, 0.82, 0.86, 0.86, 0.88],
        satShadow=0.42,
        satMid=0.78,
        satHighlight=0.55,
        shadowTintAB=[0.0, 0.0],
        midTintAB=[0.001, 0.001],
        highTintAB=[0.002, 0.003],
    ),
    "cinestill_400d": _stock(
        id="cinestill_400d",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.07,
        negativeGamma=0.56,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.4,
        negDMin=0.16,
        negDMax=2.35,
        negShoulderSoftness=1.05,
        couplerStrength=0.55,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.45,
        printMidTone=0.2853,
        printDMin=0.05,
        printDMax=2.8,
        paperBlack=0.0,
        saturation=1.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.36,
        halationRadiusWide=0.012,
        halationRadiusCore=0.0042,
        halationTint=[1.0, 0.3, 0.08],
        grainSigma=0.022,
        grainScale=1.0,
        grainDyeCloudSize=1.7,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.08, -0.04],
        specMatrixRow1=[-0.03, 0.96, 0.07],
        specMatrixRow2=[0.01, 0.08, 0.91],
        hueShift=[0.0, 0.0, 0.01, 0.02, 0.01, 0.0],
        hueSat=[1.02, 1.0, 1.02, 1.06, 1.02, 1.0],
        satShadow=0.52,
        satMid=1.0,
        satHighlight=0.72,
        shadowTintAB=[-0.001, 0.003],
        midTintAB=[0.002, 0.001],
        highTintAB=[0.004, 0.003],
    ),
    "cinestill_800t": _stock(
        id="cinestill_800t",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.08,
        negativeGamma=0.58,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.4,
        negDMin=0.15,
        negDMax=2.4,
        negShoulderSoftness=1.05,
        couplerStrength=0.9,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.45,
        printMidTone=0.2905,
        printDMin=0.05,
        printDMax=2.82,
        paperBlack=0.0,
        saturation=1.02,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.62,
        halationRadiusWide=0.016,
        halationRadiusCore=0.0056,
        halationTint=[1.0, 0.28, 0.06],
        grainSigma=0.026,
        grainScale=1.15,
        grainDyeCloudSize=1.8,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.97, 0.07, -0.04],
        specMatrixRow1=[-0.03, 0.95, 0.08],
        specMatrixRow2=[0.02, 0.07, 0.91],
        hueShift=[0.0, -0.01, 0.0, 0.03, 0.02, 0.0],
        hueSat=[1.0, 0.98, 1.0, 1.08, 1.06, 1.0],
        satShadow=0.5,
        satMid=0.98,
        satHighlight=0.7,
        shadowTintAB=[-0.002, 0.004],
        midTintAB=[0.001, 0.0],
        highTintAB=[0.004, 0.002],
    ),
    "fuji_acros_100": _stock(
        id="fuji_acros_100",
        printStockName="Fuji 3513 (B&W Print)",
        monochrome=True,
        processType=3,
        evOffset=0.0,
        channelCrosstalk=0.0,
        negativeGamma=0.62,
        negToeWidth=0.14,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.18,
        negDMax=2.58,
        negShoulderSoftness=1.0,
        couplerStrength=0.0,
        couplerRow0=[0.0, 0.0, 0.0],
        couplerRow1=[0.0, 0.0, 0.0],
        couplerRow2=[0.0, 0.0, 0.0],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.72,
        printMidTone=0.2493,
        printDMin=0.04,
        printDMax=2.88,
        paperBlack=0.0,
        saturation=0.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.08,
        halationRadiusWide=0.008,
        halationRadiusCore=0.0028,
        halationTint=[1.0, 0.72, 0.5],
        grainSigma=0.014,
        grainScale=0.8,
        grainDyeCloudSize=1.4,
        highlightDesatStart=0.6,
        highlightDesatStrength=0.35,
        whitePoint=0.97,
        specMatrixRow0=[0.24, 0.58, 0.18],
        specMatrixRow1=[0.0, 0.0, 0.0],
        specMatrixRow2=[0.0, 0.0, 0.0],
        hueShift=[0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        hueSat=[1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        satShadow=0.0,
        satMid=0.0,
        satHighlight=0.0,
        shadowTintAB=[0.0, 0.0],
        midTintAB=[0.0, 0.0],
        highTintAB=[0.0, 0.0],
    ),
    "fuji_astia_soft": _stock(
        id="fuji_astia_soft",
        printStockName="Fuji 3513",
        monochrome=False,
        processType=2,
        evOffset=0.0,
        channelCrosstalk=0.05,
        negativeGamma=0.6,
        negToeWidth=0.12,
        negToeKnee=-1.35,
        negShoulderKnee=1.32,
        negDMin=0.12,
        negDMax=2.5,
        negShoulderSoftness=1.0,
        couplerStrength=0.3,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.62,
        printMidTone=0.2811,
        printDMin=0.045,
        printDMax=2.92,
        paperBlack=0.0,
        saturation=0.92,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.24,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.014,
        grainScale=1.0,
        grainDyeCloudSize=1.4,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.08, -0.04],
        specMatrixRow1=[-0.03, 0.96, 0.07],
        specMatrixRow2=[0.02, 0.07, 0.91],
        hueShift=[0.0, 0.01, 0.02, 0.02, 0.0, 0.0],
        hueSat=[0.94, 0.94, 0.96, 0.98, 0.94, 0.94],
        satShadow=0.52,
        satMid=0.92,
        satHighlight=0.68,
        shadowTintAB=[-0.001, 0.002],
        midTintAB=[0.001, 0.001],
        highTintAB=[0.003, 0.003],
    ),
    "fuji_classic_chrome": _stock(
        id="fuji_classic_chrome",
        printStockName="Fuji 3513",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.55,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.42,
        negDMin=0.16,
        negDMax=2.32,
        negShoulderSoftness=1.05,
        couplerStrength=0.48,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.35,
        printMidTone=0.2893,
        printDMin=0.05,
        printDMax=2.8,
        paperBlack=0.0,
        saturation=0.72,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.24,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.016,
        grainScale=1.0,
        grainDyeCloudSize=1.5,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.95, 0.09, -0.04],
        specMatrixRow1=[-0.03, 0.96, 0.07],
        specMatrixRow2=[0.02, 0.08, 0.9],
        hueShift=[-0.01, 0.01, 0.02, 0.03, 0.01, 0.0],
        hueSat=[0.78, 0.76, 0.8, 0.86, 0.82, 0.8],
        satShadow=0.48,
        satMid=0.82,
        satHighlight=0.58,
        shadowTintAB=[-0.002, 0.004],
        midTintAB=[0.0, 0.001],
        highTintAB=[0.004, 0.004],
    ),
    "fuji_classic_neg": _stock(
        id="fuji_classic_neg",
        printStockName="Fuji 3513",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.07,
        negativeGamma=0.6,
        negToeWidth=0.14,
        negToeKnee=-1.42,
        negShoulderKnee=1.38,
        negDMin=0.15,
        negDMax=2.45,
        negShoulderSoftness=1.02,
        couplerStrength=0.62,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.75,
        printMidTone=0.2949,
        printDMin=0.05,
        printDMax=2.86,
        paperBlack=0.0,
        saturation=1.05,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.28,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.02,
        grainScale=1.0,
        grainDyeCloudSize=1.6,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.08, -0.04],
        specMatrixRow1=[-0.04, 0.96, 0.08],
        specMatrixRow2=[0.03, 0.08, 0.89],
        hueShift=[-0.02, 0.02, 0.04, 0.05, 0.03, 0.0],
        hueSat=[1.02, 1.04, 1.08, 1.1, 1.06, 1.0],
        satShadow=0.56,
        satMid=1.02,
        satHighlight=0.74,
        shadowTintAB=[-0.005, -0.007],
        midTintAB=[0.0, 0.0],
        highTintAB=[0.007, 0.004],
    ),
    "fuji_pro_400h": _stock(
        id="fuji_pro_400h",
        printStockName="Fuji 3513",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.55,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.42,
        negDMin=0.16,
        negDMax=2.32,
        negShoulderSoftness=1.05,
        couplerStrength=0.48,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.15,
        printMidTone=0.2793,
        printDMin=0.05,
        printDMax=2.78,
        paperBlack=0.0,
        saturation=0.92,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.24,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.017,
        grainScale=0.9,
        grainDyeCloudSize=1.5,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.95, 0.09, -0.04],
        specMatrixRow1=[-0.03, 0.96, 0.07],
        specMatrixRow2=[0.02, 0.09, 0.89],
        hueShift=[-0.01, 0.0, 0.02, 0.04, 0.01, 0.0],
        hueSat=[0.94, 0.92, 0.96, 1.02, 0.96, 0.94],
        satShadow=0.56,
        satMid=0.94,
        satHighlight=0.7,
        shadowTintAB=[-0.002, 0.004],
        midTintAB=[-0.001, 0.002],
        highTintAB=[0.002, 0.004],
    ),
    "fuji_provia_100f": _stock(
        id="fuji_provia_100f",
        printStockName="Fuji 3513",
        monochrome=False,
        processType=2,
        evOffset=0.0,
        channelCrosstalk=0.05,
        negativeGamma=0.62,
        negToeWidth=0.12,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.12,
        negDMax=2.55,
        negShoulderSoftness=1.0,
        couplerStrength=0.34,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.85,
        printMidTone=0.29,
        printDMin=0.045,
        printDMax=2.95,
        paperBlack=0.0,
        saturation=1.04,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.26,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.31, 0.09],
        grainSigma=0.013,
        grainScale=0.85,
        grainDyeCloudSize=1.4,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.08, -0.04],
        specMatrixRow1=[-0.03, 0.96, 0.07],
        specMatrixRow2=[0.02, 0.07, 0.91],
        hueShift=[0.0, 0.01, 0.02, 0.02, 0.0, 0.0],
        hueSat=[1.02, 1.0, 1.04, 1.04, 1.02, 1.0],
        satShadow=0.55,
        satMid=1.02,
        satHighlight=0.76,
        shadowTintAB=[-0.001, 0.002],
        midTintAB=[0.0, 0.0],
        highTintAB=[0.002, 0.002],
    ),
    "fuji_reala_ace": _stock(
        id="fuji_reala_ace",
        printStockName="Fuji 3513",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.57,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.4,
        negDMin=0.16,
        negDMax=2.36,
        negShoulderSoftness=1.04,
        couplerStrength=0.52,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.45,
        printMidTone=0.2875,
        printDMin=0.05,
        printDMax=2.82,
        paperBlack=0.0,
        saturation=0.98,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.25,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.017,
        grainScale=1.0,
        grainDyeCloudSize=1.5,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.08, -0.04],
        specMatrixRow1=[-0.03, 0.96, 0.07],
        specMatrixRow2=[0.01, 0.07, 0.92],
        hueShift=[0.0, 0.01, 0.02, 0.02, 0.0, 0.0],
        hueSat=[1.0, 1.0, 1.02, 1.04, 1.0, 0.98],
        satShadow=0.55,
        satMid=0.98,
        satHighlight=0.72,
        shadowTintAB=[-0.001, 0.002],
        midTintAB=[0.001, 0.001],
        highTintAB=[0.003, 0.003],
    ),
    "fuji_velvia_50": _stock(
        id="fuji_velvia_50",
        printStockName="Fuji 3513",
        monochrome=False,
        processType=2,
        evOffset=0.0,
        channelCrosstalk=0.04,
        negativeGamma=0.64,
        negToeWidth=0.11,
        negToeKnee=-1.35,
        negShoulderKnee=1.28,
        negDMin=0.12,
        negDMax=2.6,
        negShoulderSoftness=0.95,
        couplerStrength=0.36,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=3.02,
        printMidTone=0.2856,
        printDMin=0.045,
        printDMax=2.98,
        paperBlack=0.0,
        saturation=1.22,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.3,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.29, 0.07],
        grainSigma=0.012,
        grainScale=0.8,
        grainDyeCloudSize=1.3,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.97, 0.07, -0.04],
        specMatrixRow1=[-0.04, 0.96, 0.08],
        specMatrixRow2=[0.02, 0.06, 0.92],
        hueShift=[0.02, 0.01, 0.02, 0.03, 0.03, 0.01],
        hueSat=[1.22, 1.16, 1.24, 1.2, 1.22, 1.16],
        satShadow=0.62,
        satMid=1.2,
        satHighlight=0.86,
        shadowTintAB=[-0.002, 0.002],
        midTintAB=[0.001, 0.0],
        highTintAB=[0.002, 0.001],
    ),
    "ilford_hp5_400": _stock(
        id="ilford_hp5_400",
        printStockName="Kodak 2383 (B&W Print)",
        monochrome=True,
        processType=3,
        evOffset=0.0,
        channelCrosstalk=0.0,
        negativeGamma=0.66,
        negToeWidth=0.14,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.2,
        negDMax=2.62,
        negShoulderSoftness=1.0,
        couplerStrength=0.0,
        couplerRow0=[0.0, 0.0, 0.0],
        couplerRow1=[0.0, 0.0, 0.0],
        couplerRow2=[0.0, 0.0, 0.0],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.84,
        printMidTone=0.2398,
        printDMin=0.04,
        printDMax=2.9,
        paperBlack=0.0,
        saturation=0.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.08,
        halationRadiusWide=0.008,
        halationRadiusCore=0.0028,
        halationTint=[1.0, 0.72, 0.5],
        grainSigma=0.03,
        grainScale=1.15,
        grainDyeCloudSize=1.9,
        highlightDesatStart=0.6,
        highlightDesatStrength=0.35,
        whitePoint=0.97,
        specMatrixRow0=[0.31, 0.58, 0.11],
        specMatrixRow1=[0.0, 0.0, 0.0],
        specMatrixRow2=[0.0, 0.0, 0.0],
        hueShift=[0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        hueSat=[1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        satShadow=0.0,
        satMid=0.0,
        satHighlight=0.0,
        shadowTintAB=[0.0, 0.0],
        midTintAB=[0.0, 0.0],
        highTintAB=[0.0, 0.0],
    ),
    "kodak_ektar_100": _stock(
        id="kodak_ektar_100",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.07,
        negativeGamma=0.6,
        negToeWidth=0.13,
        negToeKnee=-1.42,
        negShoulderKnee=1.36,
        negDMin=0.15,
        negDMax=2.45,
        negShoulderSoftness=1.0,
        couplerStrength=0.62,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.78,
        printMidTone=0.2884,
        printDMin=0.048,
        printDMax=2.88,
        paperBlack=0.0,
        saturation=1.1,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.26,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.3, 0.09],
        grainSigma=0.013,
        grainScale=0.8,
        grainDyeCloudSize=1.4,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.97, 0.07, -0.04],
        specMatrixRow1=[-0.04, 0.96, 0.08],
        specMatrixRow2=[0.02, 0.06, 0.92],
        hueShift=[0.0, 0.01, 0.02, 0.02, 0.02, 0.0],
        hueSat=[1.08, 1.04, 1.08, 1.08, 1.08, 1.04],
        satShadow=0.58,
        satMid=1.06,
        satHighlight=0.78,
        shadowTintAB=[-0.002, 0.002],
        midTintAB=[0.001, 0.0],
        highTintAB=[0.003, 0.002],
    ),
    "kodak_gold_200": _stock(
        id="kodak_gold_200",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.07,
        negativeGamma=0.57,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.4,
        negDMin=0.16,
        negDMax=2.38,
        negShoulderSoftness=1.05,
        couplerStrength=0.55,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.45,
        printMidTone=0.2858,
        printDMin=0.05,
        printDMax=2.82,
        paperBlack=0.0,
        saturation=1.02,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.28,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.022,
        grainScale=1.0,
        grainDyeCloudSize=1.7,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.97, 0.07, -0.04],
        specMatrixRow1=[-0.03, 0.95, 0.08],
        specMatrixRow2=[0.02, 0.08, 0.9],
        hueShift=[0.01, 0.03, 0.03, 0.01, 0.0, 0.0],
        hueSat=[1.04, 1.08, 1.04, 0.98, 0.98, 1.0],
        satShadow=0.54,
        satMid=1.0,
        satHighlight=0.74,
        shadowTintAB=[0.0, 0.001],
        midTintAB=[0.002, 0.002],
        highTintAB=[0.004, 0.003],
    ),
    "kodak_portra_160": _stock(
        id="kodak_portra_160",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.54,
        negToeWidth=0.15,
        negToeKnee=-1.46,
        negShoulderKnee=1.44,
        negDMin=0.16,
        negDMax=2.3,
        negShoulderSoftness=1.06,
        couplerStrength=0.48,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.25,
        printMidTone=0.2876,
        printDMin=0.05,
        printDMax=2.8,
        paperBlack=0.0,
        saturation=0.94,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.22,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.011,
        grainScale=0.7,
        grainDyeCloudSize=1.4,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.08, -0.04],
        specMatrixRow1=[-0.03, 0.96, 0.07],
        specMatrixRow2=[0.01, 0.08, 0.91],
        hueShift=[0.0, 0.01, 0.02, 0.01, 0.0, 0.0],
        hueSat=[0.96, 0.96, 0.98, 1.0, 0.96, 0.96],
        satShadow=0.55,
        satMid=0.94,
        satHighlight=0.7,
        shadowTintAB=[-0.001, 0.002],
        midTintAB=[0.002, 0.002],
        highTintAB=[0.004, 0.004],
    ),
    "kodak_portra_400": _stock(
        id="kodak_portra_400",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.55,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.42,
        negDMin=0.16,
        negDMax=2.34,
        negShoulderSoftness=1.05,
        couplerStrength=0.62,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.3,
        printMidTone=0.2835,
        printDMin=0.05,
        printDMax=2.82,
        paperBlack=0.0,
        saturation=0.96,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.26,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.017,
        grainScale=0.85,
        grainDyeCloudSize=1.5,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.97, 0.07, -0.04],
        specMatrixRow1=[-0.03, 0.96, 0.07],
        specMatrixRow2=[0.01, 0.08, 0.91],
        hueShift=[0.0, 0.01, 0.02, 0.02, 0.0, 0.0],
        hueSat=[0.98, 0.98, 1.0, 1.02, 0.98, 0.96],
        satShadow=0.56,
        satMid=0.96,
        satHighlight=0.72,
        shadowTintAB=[-0.001, 0.002],
        midTintAB=[0.003, 0.002],
        highTintAB=[0.005, 0.004],
    ),
    "kodak_portra_800": _stock(
        id="kodak_portra_800",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.56,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.42,
        negDMin=0.16,
        negDMax=2.36,
        negShoulderSoftness=1.05,
        couplerStrength=0.54,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.28,
        printMidTone=0.2799,
        printDMin=0.05,
        printDMax=2.82,
        paperBlack=0.0,
        saturation=0.98,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.28,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.022,
        grainScale=1.0,
        grainDyeCloudSize=1.7,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.97, 0.07, -0.04],
        specMatrixRow1=[-0.03, 0.95, 0.08],
        specMatrixRow2=[0.02, 0.08, 0.9],
        hueShift=[0.01, 0.02, 0.02, 0.0, 0.0, 0.0],
        hueSat=[1.0, 1.02, 1.0, 0.98, 0.98, 0.98],
        satShadow=0.58,
        satMid=0.98,
        satHighlight=0.74,
        shadowTintAB=[0.0, 0.001],
        midTintAB=[0.002, 0.001],
        highTintAB=[0.003, 0.002],
    ),
    "kodak_trix_400": _stock(
        id="kodak_trix_400",
        printStockName="Kodak 2383 (B&W Print)",
        monochrome=True,
        processType=3,
        evOffset=0.0,
        channelCrosstalk=0.0,
        negativeGamma=0.7,
        negToeWidth=0.14,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.22,
        negDMax=2.65,
        negShoulderSoftness=1.0,
        couplerStrength=0.0,
        couplerRow0=[0.0, 0.0, 0.0],
        couplerRow1=[0.0, 0.0, 0.0],
        couplerRow2=[0.0, 0.0, 0.0],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.9,
        printMidTone=0.2351,
        printDMin=0.04,
        printDMax=2.92,
        paperBlack=0.0,
        saturation=0.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.08,
        halationRadiusWide=0.008,
        halationRadiusCore=0.0028,
        halationTint=[1.0, 0.72, 0.5],
        grainSigma=0.034,
        grainScale=1.25,
        grainDyeCloudSize=2.0,
        highlightDesatStart=0.6,
        highlightDesatStrength=0.35,
        whitePoint=0.97,
        specMatrixRow0=[0.3, 0.59, 0.11],
        specMatrixRow1=[0.0, 0.0, 0.0],
        specMatrixRow2=[0.0, 0.0, 0.0],
        hueShift=[0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        hueSat=[1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        satShadow=0.0,
        satMid=0.0,
        satHighlight=0.0,
        shadowTintAB=[0.0, 0.0],
        midTintAB=[0.0, 0.0],
        highTintAB=[0.0, 0.0],
    ),
    "kodak_ultramax_400": _stock(
        id="kodak_ultramax_400",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=1,
        evOffset=0.0,
        channelCrosstalk=0.07,
        negativeGamma=0.57,
        negToeWidth=0.15,
        negToeKnee=-1.45,
        negShoulderKnee=1.4,
        negDMin=0.16,
        negDMax=2.38,
        negShoulderSoftness=1.05,
        couplerStrength=0.55,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=0.0,
        printFilterTint=0.0,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.48,
        printMidTone=0.2858,
        printDMin=0.05,
        printDMax=2.82,
        paperBlack=0.0,
        saturation=1.06,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.28,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.1],
        grainSigma=0.023,
        grainScale=1.0,
        grainDyeCloudSize=1.7,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.08, -0.04],
        specMatrixRow1=[-0.04, 0.96, 0.08],
        specMatrixRow2=[0.03, 0.07, 0.9],
        hueShift=[0.0, 0.01, 0.02, 0.03, 0.03, 0.0],
        hueSat=[1.06, 1.02, 1.04, 1.08, 1.08, 1.02],
        satShadow=0.54,
        satMid=1.02,
        satHighlight=0.74,
        shadowTintAB=[-0.001, 0.003],
        midTintAB=[0.002, 0.001],
        highTintAB=[0.005, 0.003],
    ),
    "kodak_vision3_50d_2383": _stock(
        id="kodak_vision3_50d_2383",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=0,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.6,
        negToeWidth=0.12,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.14,
        negDMax=2.5,
        negShoulderSoftness=1.0,
        couplerStrength=0.82,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=-0.005,
        printFilterTint=0.001,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.95,
        printMidTone=0.28,
        printDMin=0.045,
        printDMax=2.9,
        paperBlack=0.0,
        saturation=1.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.35,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.31, 0.08],
        grainSigma=0.014,
        grainScale=0.8,
        grainDyeCloudSize=1.6,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.95, 0.1, -0.05],
        specMatrixRow1=[-0.04, 0.98, 0.06],
        specMatrixRow2=[0.01, 0.05, 0.94],
        hueShift=[0.0, 0.01, 0.01, 0.0, 0.0, 0.0],
        hueSat=[1.02, 1.0, 1.02, 1.0, 0.99, 1.0],
        satShadow=0.56,
        satMid=1.0,
        satHighlight=0.76,
        shadowTintAB=[-0.001, 0.002],
        midTintAB=[0.001, 0.0],
        highTintAB=[0.002, 0.003],
    ),
    "vision3_250d_2383": _stock(
        id="vision3_250d_2383",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=0,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.61,
        negToeWidth=0.12,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.14,
        negDMax=2.52,
        negShoulderSoftness=1.0,
        couplerStrength=0.8,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=-0.006,
        printFilterTint=0.0015,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.9,
        printMidTone=0.282,
        printDMin=0.045,
        printDMax=2.88,
        paperBlack=0.0,
        saturation=1.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.42,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.32, 0.09],
        grainSigma=0.018,
        grainScale=1.0,
        grainDyeCloudSize=1.6,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.09, -0.05],
        specMatrixRow1=[-0.03, 0.97, 0.06],
        specMatrixRow2=[0.01, 0.06, 0.93],
        hueShift=[0.0, 0.01, 0.0, -0.01, 0.0, 0.0],
        hueSat=[1.02, 1.0, 1.02, 1.02, 1.0, 1.0],
        satShadow=0.55,
        satMid=1.0,
        satHighlight=0.75,
        shadowTintAB=[0.0, 0.002],
        midTintAB=[0.001, 0.0],
        highTintAB=[0.002, 0.002],
    ),
    "vision3_500t_2383": _stock(
        id="vision3_500t_2383",
        printStockName="Kodak 2383",
        monochrome=False,
        processType=0,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.62,
        negToeWidth=0.12,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.14,
        negDMax=2.55,
        negShoulderSoftness=1.0,
        couplerStrength=0.85,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=-0.004,
        printFilterTint=0.001,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.9,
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
        halationTint=[1.0, 0.3, 0.07],
        grainSigma=0.021,
        grainScale=1.0,
        grainDyeCloudSize=1.6,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.97, 0.08, -0.05],
        specMatrixRow1=[-0.04, 0.96, 0.08],
        specMatrixRow2=[0.02, 0.07, 0.91],
        hueShift=[0.0, -0.01, 0.0, 0.01, 0.0, 0.0],
        hueSat=[1.0, 0.98, 1.0, 1.02, 1.02, 1.0],
        satShadow=0.52,
        satMid=0.98,
        satHighlight=0.72,
        shadowTintAB=[-0.002, 0.001],
        midTintAB=[0.001, 0.0],
        highTintAB=[0.003, 0.002],
    ),
    "vision3_500t_3513": _stock(
        id="vision3_500t_3513",
        printStockName="Fuji 3513",
        monochrome=False,
        processType=0,
        evOffset=0.0,
        channelCrosstalk=0.06,
        negativeGamma=0.62,
        negToeWidth=0.125,
        negToeKnee=-1.35,
        negShoulderKnee=1.3,
        negDMin=0.14,
        negDMax=2.56,
        negShoulderSoftness=1.0,
        couplerStrength=0.85,
        couplerRow0=[-0.36, 0.18, 0.18],
        couplerRow1=[0.18, -0.36, 0.18],
        couplerRow2=[0.18, 0.18, -0.36],
        printFilterWarmth=-0.002,
        printFilterTint=0.003,
        inputBalanceRGB=[1.0, 1.0, 1.0],
        printGamma=2.65,
        printMidTone=0.274,
        printDMin=0.05,
        printDMax=2.78,
        paperBlack=0.0,
        saturation=1.0,
        fadeLift=0.0,
        halationThreshold=1.0,
        halationStrength=0.5,
        halationRadiusWide=0.014,
        halationRadiusCore=0.0049,
        halationTint=[1.0, 0.3, 0.08],
        grainSigma=0.022,
        grainScale=1.05,
        grainDyeCloudSize=1.6,
        highlightDesatStart=0.58,
        highlightDesatStrength=0.42,
        whitePoint=0.98,
        specMatrixRow0=[0.96, 0.08, -0.04],
        specMatrixRow1=[-0.03, 0.95, 0.08],
        specMatrixRow2=[0.03, 0.07, 0.9],
        hueShift=[0.0, 0.0, 0.01, 0.02, 0.01, 0.0],
        hueSat=[0.98, 0.98, 1.0, 1.04, 1.04, 0.98],
        satShadow=0.5,
        satMid=0.96,
        satHighlight=0.7,
        shadowTintAB=[-0.002, 0.003],
        midTintAB=[0.0, 0.001],
        highTintAB=[0.002, 0.003],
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
    print_contrast: float = 1.0,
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
    contrast = (
        min(max(float(print_contrast), 0.25), 4.0)
        if math.isfinite(float(print_contrast))
        else 1.0
    )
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
            max(params["printGamma"] * contrast, 0.1),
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
        "specMatrixRow0": row(params["specMatrixRow0"]),
        "specMatrixRow1": row(params["specMatrixRow1"]),
        "specMatrixRow2": row(params["specMatrixRow2"]),
        "process": [int(params["processType"]), 0, 0, 0],
        "hueShiftA": _six_a(params["hueShift"], 0.0),
        "hueShiftB": _six_b(params["hueShift"], 0.0),
        "hueSatA": _six_a(params["hueSat"], 1.0),
        "hueSatB": _six_b(params["hueSat"], 1.0),
        "satTone": [
            max(float(params["satShadow"]), 0.0) if math.isfinite(float(params["satShadow"])) else 0.0,
            max(float(params["satMid"]), 0.0) if math.isfinite(float(params["satMid"])) else 0.0,
            max(float(params["satHighlight"]), 0.0) if math.isfinite(float(params["satHighlight"])) else 0.0,
            0.0,
        ],
        "shadowTintAB": _tint_ab(params["shadowTintAB"]),
        "midTintAB": _tint_ab(params["midTintAB"]),
        "highTintAB": _tint_ab(params["highTintAB"]),
    }


def _six_a(values, fallback: float):
    vals = list(values) + [fallback] * 6
    return [float(v) if math.isfinite(float(v)) else fallback for v in vals[:4]]


def _six_b(values, fallback: float):
    vals = list(values) + [fallback] * 6
    return [
        float(vals[4]) if math.isfinite(float(vals[4])) else fallback,
        float(vals[5]) if math.isfinite(float(vals[5])) else fallback,
        0.0,
        0.0,
    ]


def _tint_ab(values):
    vals = list(values) + [0.0, 0.0]
    a = float(vals[0]) if math.isfinite(float(vals[0])) else 0.0
    b = float(vals[1]) if math.isfinite(float(vals[1])) else 0.0
    return [a, b, 0.0, 0.0]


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


# ---------------------------------------------------------------------------
# Stage 10E 3D color science: OKLab helpers, 6-sector hue shaping, gamut-safe
# compression and the 4-stage point transform (mirrors SpectralFilmV3Common.h /
# SpectralFilmV3.metal exactly).
# ---------------------------------------------------------------------------

HUE_ANCHORS = (0.51, 1.92, 2.48, 3.40, 4.61, 5.75)  # R, Y, G, C, B, M (radians)
TWO_PI = 2.0 * math.pi


def smootherstep01(t):
    c = np.clip(np.asarray(t, dtype=np.float64), 0.0, 1.0)
    return c * c * c * (c * (c * 6.0 - 15.0) + 10.0)


def hue_shift_and_sat(h, shift_a, shift_b, sat_a, sat_b):
    """C2 smootherstep blend between adjacent canonical OKLab hue anchors (weights sum to 1).

    Accepts a scalar or a NumPy array of hue angles (radians); scalar inputs return floats.
    """
    scalar = np.ndim(h) == 0
    angles = np.asarray(h, dtype=np.float64)
    anchors = np.asarray(HUE_ANCHORS, dtype=np.float64)
    # Extended anchor axis: [a5 - 2π, a0, a1, a2, a3, a4, a5, a0 + 2π] (7 segments).
    extended = np.concatenate(([anchors[5] - TWO_PI], anchors, [anchors[0] + TWO_PI]))
    segment = np.searchsorted(extended, angles, side="right") - 1
    segment = np.clip(segment, 0, 6)
    left = extended[segment]
    right = extended[segment + 1]
    t = (angles - left) / np.maximum(right - left, 1e-12)
    i0 = np.where((segment == 0) | (segment == 6), 5, segment - 1)
    i1 = (i0 + 1) % 6
    shift_values = np.array(
        [shift_a[0], shift_a[1], shift_a[2], shift_a[3], shift_b[0], shift_b[1]],
        dtype=np.float64,
    )
    sat_values = np.array(
        [sat_a[0], sat_a[1], sat_a[2], sat_a[3], sat_b[0], sat_b[1]],
        dtype=np.float64,
    )
    w1 = smootherstep01(t)
    w0 = 1.0 - w1
    dh = w0 * shift_values[i0] + w1 * shift_values[i1]
    hs = w0 * sat_values[i0] + w1 * sat_values[i1]
    if scalar:
        return float(dh), float(hs)
    return dh, hs


def linear_to_oklab(rgb):
    c = np.maximum(np.asarray(rgb, dtype=np.float64), 0.0)
    l = 0.4122214708 * c[..., 0] + 0.5363325363 * c[..., 1] + 0.0514459929 * c[..., 2]
    m = 0.2119034982 * c[..., 0] + 0.6806995451 * c[..., 1] + 0.1073969566 * c[..., 2]
    s = 0.0883024619 * c[..., 0] + 0.2817188376 * c[..., 1] + 0.6299787005 * c[..., 2]
    l_ = np.cbrt(l)
    m_ = np.cbrt(m)
    s_ = np.cbrt(s)
    return np.stack(
        [
            0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_,
        ],
        axis=-1,
    )


def oklab_to_linear(lab):
    lab = np.asarray(lab, dtype=np.float64)
    l_ = lab[..., 0] + 0.3963377774 * lab[..., 1] + 0.2158037573 * lab[..., 2]
    m_ = lab[..., 0] - 0.1055613458 * lab[..., 1] - 0.0638541728 * lab[..., 2]
    s_ = lab[..., 0] - 0.0894841775 * lab[..., 1] - 1.2914855480 * lab[..., 2]
    l = l_ * l_ * l_
    m = m_ * m_ * m_
    s = s_ * s_ * s_
    return np.stack(
        [
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
        ],
        axis=-1,
    )


def _in_gamut(rgb) -> bool:
    return bool(np.all(rgb >= 0.0) and np.all(rgb <= 1.0))


def gamut_safe_oklab_to_linear(lab):
    """Constant-L chroma compression: in-gamut pixels unchanged, out-of-gamut binary-searched."""
    rgb = oklab_to_linear(lab)
    if _in_gamut(rgb):
        return rgb
    lo, hi = 0.0, 1.0
    best = oklab_to_linear(np.array([lab[0], 0.0, 0.0]))
    for _ in range(8):
        mid = 0.5 * (lo + hi)
        cand = oklab_to_linear(np.array([lab[0], lab[1] * mid, lab[2] * mid]))
        if _in_gamut(cand):
            lo = mid
            best = cand
        else:
            hi = mid
    return np.clip(best, 0.0, 1.0)


def print_density_process(density_delta, u, process: int):
    d_min = u["printRange"][0]
    d_max = max(u["printRange"][1], d_min + 1e-4)
    delta = d_max - d_min
    gamma = max(u["printTone"][2], 0.1)
    frac = min(max(u["printTone"][3], 0.01), 0.99)
    mid_logit = math.log(frac / (1.0 - frac))
    k = 4.0 * gamma / delta
    arg = np.clip(mid_logit - k * np.asarray(density_delta, dtype=np.float64), -60.0, 60.0)
    sig = 1.0 / (1.0 + np.exp(-arg))
    if process == 1:
        soft = sig * sig * (3.0 - 2.0 * sig)
        sig = sig * (1.0 - 0.35) + soft * 0.35
    elif process == 2:
        sig = np.power(np.maximum(sig, 0.0), 1.12)
    return d_min + delta * sig


def _shape_oklab(linear, u):
    """Per-pixel analytical OKLab shaping (fully vectorized, 8-step gamut compression)."""
    lab = linear_to_oklab(linear)
    shape = lab.shape
    flat = lab.reshape(-1, 3)
    shift_a, shift_b = u["hueShiftA"], u["hueShiftB"]
    sat_a, sat_b = u["hueSatA"], u["hueSatB"]
    sat_tone = u["satTone"]
    shadow_tint = u["shadowTintAB"]
    mid_tint = u["midTintAB"]
    high_tint = u["highTintAB"]
    global_sat = max(float(u["printLook"][0]), 0.0)
    L = np.clip(flat[:, 0], 0.0, 1.0)
    a = flat[:, 1].copy()
    b = flat[:, 2].copy()
    chroma = np.hypot(a, b)
    colored = chroma > 1e-7
    if np.any(colored):
        h = np.arctan2(b[colored], a[colored])
        h = np.where(h < 0.0, h + TWO_PI, h)
        dh, hs = hue_shift_and_sat(h, shift_a, shift_b, sat_a, sat_b)
        w_shadow = 1.0 - smoothstep(0.0, 0.5, L[colored])
        w_high = smoothstep(0.5, 1.0, L[colored])
        w_mid = np.maximum(0.0, 1.0 - w_shadow - w_high)
        env = w_shadow * sat_tone[0] + w_mid * sat_tone[1] + w_high * sat_tone[2]
        shaped_chroma = chroma[colored] * hs * global_sat * env
        shaped_hue = h + dh
        a[colored] = shaped_chroma * np.cos(shaped_hue)
        b[colored] = shaped_chroma * np.sin(shaped_hue)
    w_s = smoothstep(0.0, 0.12, L) * (1.0 - smoothstep(0.28, 0.52, L))
    w_m = smoothstep(0.25, 0.45, L) * (1.0 - smoothstep(0.55, 0.78, L))
    w_h = smoothstep(0.48, 0.72, L) * (1.0 - smoothstep(0.88, 1.0, L))
    a = a + w_s * shadow_tint[0] + w_m * mid_tint[0] + w_h * high_tint[0]
    b = b + w_s * shadow_tint[1] + w_m * mid_tint[1] + w_h * high_tint[1]

    lab2 = np.stack([L, a, b], axis=-1)
    rgb = oklab_to_linear(lab2)
    in_gamut = np.all((rgb >= 0.0) & (rgb <= 1.0), axis=-1)
    out = rgb.copy()
    if not np.all(in_gamut):
        bad = ~in_gamut
        Lb = L[bad]
        ab = a[bad]
        bb = b[bad]
        lo = np.zeros(Lb.shape, dtype=np.float64)
        hi = np.ones(Lb.shape, dtype=np.float64)
        zeros = np.zeros_like(Lb)
        best = oklab_to_linear(np.stack([Lb, zeros, zeros], axis=-1))
        for _ in range(8):
            mid = 0.5 * (lo + hi)
            cand = oklab_to_linear(np.stack([Lb, ab * mid, bb * mid], axis=-1))
            ok = np.all((cand >= 0.0) & (cand <= 1.0), axis=-1)
            lo = np.where(ok, mid, lo)
            hi = np.where(ok, hi, mid)
            best = np.where(ok[:, None], cand, best)
        out[bad] = np.clip(best, 0.0, 1.0)
    return out.reshape(shape)


def point_transform_uniform(rgb, u):
    scene = np.maximum(sanitize(np.asarray(rgb, dtype=np.float64)), 0.0)
    gain = np.clip(sanitize(np.asarray(u["printLook"][1:4], dtype=np.float64)), 0.05, 8.0)
    scene = scene * gain
    mono = (u["dimensions"][3] & 1) != 0
    process = int(u["process"][0])

    # Stage A.1: deep-shadow chroma damping (C1 smoothstep 0.0005..0.015 luma).
    y0 = luma(scene)
    damp = smoothstep(0.0005, 0.015, y0)
    scene = luma(scene)[..., None] * (1.0 - damp[..., None]) + scene * damp[..., None]

    # Stage A.2: row-normalized spectral sensitization matrix / mono channel weights.
    if mono:
        y_mono = np.einsum("...c,c->...", scene, np.asarray(u["specMatrixRow0"][:3], dtype=np.float64))
        spec = np.repeat(np.maximum(y_mono, 0.0)[..., None], 3, axis=-1)
    else:
        rows = np.asarray(
            [u["specMatrixRow0"][:3], u["specMatrixRow1"][:3], u["specMatrixRow2"][:3]],
            dtype=np.float64,
        )
        spec = np.maximum(np.einsum("...c,rc->...r", scene, rows), 0.0)

    ev = min(max(u["exposure"][0], -8.0), 8.0)
    exposed = spec * (2.0 ** ev)
    if not mono:
        crosstalk = min(max(u["exposure"][1], 0.0), 1.0)
        exposed = exposed * (1.0 - crosstalk) + luma(exposed)[..., None] * crosstalk
    log_e = np.log10(np.clip(exposed, 1e-6, 1e6))
    x = log_e - u["exposure"][2] - u["exposure"][3]

    # Stage B: 4 process-specific H&D curves.
    if mono:
        d = neg_density(x[..., 0], u)
        d_ref = float(neg_density(np.array(0.0), u))
        d_print = print_density_process(d - d_ref, u, 3)
        fade = max(u["printRange"][3], 0.0)
        floor = u["printRange"][0] + max(u["printRange"][2], 0.0)
        d_print = np.maximum(d_print - fade, floor)
        trans = np.clip(10.0 ** (-(d_print - u["printRange"][0])), 0.0, 1.0)
        linear = np.repeat(trans[..., None], 3, axis=-1)
        linear = np.maximum(linear @ P3_TO_SRGB.T, 0.0)
        linear = linear * max(u["display"][2], 0.0)
        linear = np.repeat(luma(linear)[..., None], 3, axis=-1)
        return np.clip(sanitize(linear), 0.0, 1.0)

    density = neg_density(x, u)
    strength = max(u["couplerRow0"][3], 0.0)
    if strength > 0.0:
        rel = np.maximum(density - u["negRange"][0], 0.0)
        inhibition = np.stack(
            [
                rel @ np.asarray(u["couplerRow0"][:3], dtype=np.float64),
                rel @ np.asarray(u["couplerRow1"][:3], dtype=np.float64),
                rel @ np.asarray(u["couplerRow2"][:3], dtype=np.float64),
            ],
            axis=-1,
        )
        density = np.clip(density - strength * inhibition, u["negRange"][0], u["negRange"][1])
    d_ref = float(neg_density(np.zeros(3), u)[0])
    delta = density - d_ref
    filt = np.array([0.0, -u["printTone"][1], -u["printTone"][0]], dtype=np.float64)
    delta = delta - filt
    d_print = print_density_process(delta, u, process)
    fade = max(u["printRange"][3], 0.0)
    floor = u["printRange"][0] + max(u["printRange"][2], 0.0)
    d_print = np.maximum(d_print - fade, floor)
    trans = np.clip(10.0 ** (-(d_print - u["printRange"][0])), 0.0, 1.0)
    linear = np.maximum(trans @ P3_TO_SRGB.T, 0.0)

    # Stage C: analytical OKLab shaping.
    linear = _shape_oklab(linear, u)

    # Existing highlight desat roll-off + white point.
    y = np.maximum(luma(linear), 0.0)
    roll = smoothstep(min(max(u["display"][0], 0.0), 0.999), 1.0, y)
    desat = roll * min(max(u["display"][1], 0.0), 1.0)
    linear = linear + (y[..., None] - linear) * desat[..., None]
    linear = linear * max(u["display"][2], 0.0)
    return np.clip(sanitize(linear), 0.0, 1.0)


def pipeline_input(stock_id: str, rgb) -> np.ndarray:
    """Real pipeline input to the V3/V4 point transform: Stage 10E neutral scene-linear
    preparation (virtual exposure only; CAT16 stock-gel chromatic warping is skipped)."""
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


def srgb_eotf(x):
    c = np.clip(np.asarray(x, dtype=np.float64), 0.0, 1.0)
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


# ---------------------------------------------------------------------------
# Stage 11A — Iridas .cube 3D LUT reference (mirrors CubeLUTExporter.swift)
# ---------------------------------------------------------------------------

CUBE_LUT_SIZE = 33
CUBE_LUT_ENTRIES = CUBE_LUT_SIZE ** 3


def cube_lut_lattice_linear(size: int = CUBE_LUT_SIZE, target: str = "rec709") -> np.ndarray:
    """33³ input lattice in scene-linear working space, strict R-fastest order."""
    coords = np.linspace(0.0, 1.0, size, dtype=np.float64)
    # indexing='ij' over (b, g, r) => axis0 = b, axis1 = g, axis2 = r (r fastest).
    b, g, r = np.meshgrid(coords, coords, coords, indexing="ij")
    encoded = np.stack([r, g, b], axis=-1).reshape(-1, 3)
    linear = srgb_eotf(encoded)
    if target == "displayP3":
        linear = linear @ P3_TO_SRGB.T
    return linear


def cube_lut_entries(
    stock_id: str,
    size: int = CUBE_LUT_SIZE,
    target: str = "rec709",
    ev_offset: float = 0.0,
    filter_warmth: float = 0.0,
    filter_tint: float = 0.0,
    saturation: float | None = None,
    print_contrast: float = 1.0,
) -> np.ndarray:
    """Encoded display-space RGB rows (N×3, R-fastest) baked by the NumPy Stage 10E engine."""
    params = STOCKS[stock_id]
    u = make_uniforms(
        params,
        size * size,
        size,
        grain_enabled=False,
        ev_offset=ev_offset,
        filter_warmth=filter_warmth,
        filter_tint=filter_tint,
        saturation=saturation,
        print_contrast=print_contrast,
    )
    linear = point_transform_uniform(cube_lut_lattice_linear(size, target), u)
    if target == "displayP3":
        encoded = srgb_oetf(np.clip(linear @ SRGB_TO_P3.T, 0.0, 1.0))
    else:
        encoded = srgb_oetf(linear)
    return np.clip(sanitize(encoded), 0.0, 1.0)


def serialize_cube_lut(
    entries: np.ndarray,
    stock_id: str,
    target: str = "rec709",
    size: int = CUBE_LUT_SIZE,
) -> str:
    """Serializes encoded rows into Iridas .cube text with strict R-fastest loop ordering."""
    params = STOCKS[stock_id]
    process = {0: "ECN-2", 1: "C-41", 2: "E-6", 3: "B&W"}.get(int(params["processType"]), "ECN-2")
    space = "sRGB/Rec.709" if target == "rec709" else "Display P3"
    lines = [
        "# Generated by CineGlass",
        f"# Stock: {stock_id} ({stock_id}) | Process: {process} | Space: {space}",
        f'TITLE "CineGlass {stock_id}"',
        f"LUT_3D_SIZE {size}",
        "DOMAIN_MIN 0.000000 0.000000 0.000000",
        "DOMAIN_MAX 1.000000 1.000000 1.000000",
    ]
    for b in range(size):
        for g in range(size):
            for r in range(size):
                index = r + size * g + size * size * b
                row = entries[index]
                lines.append(f"{row[0]:.6f} {row[1]:.6f} {row[2]:.6f}")
    return "\n".join(lines) + "\n"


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
    assert set(STOCKS) == set(PRIMARY_IDS)
    assert len(STOCKS) == 23
    assert parsed["kodak_trix_400"]["monochrome"] is True
    assert parsed["archival_faded_print"]["fadeLift"] == pytest.approx(0.044)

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

    # Every explicit stock maps to a real catalog JSON stock id (all 23 explicit).
    catalog_ids = {p.stem for p in list(FILM_STOCKS_DIR.glob("*.json")) + list((FILM_STOCKS_DIR / "catalog").glob("*.json"))}
    assert len(catalog_ids) == 23
    assert set(STOCKS) == catalog_ids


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
    # Stage 10E neutral scene-linear preparation (CAT16 stock-gel warping skipped for V3/V4).
    out = point_transform(params, pipeline_input(stock_id, rgb), width=8)
    for index, level in enumerate(stops):
        channels = out[index]
        assert np.all(np.isfinite(channels))
        spread = float(channels.max() - channels.min())
        if params["monochrome"]:
            assert spread < 1e-4, f"cast at {level} for {stock_id}: {channels}"
        else:
            limit = 0.03 if abs(level - 0.18) < 1e-9 else 0.10
            assert spread < limit, f"neutral cast too large at {level} for {stock_id}: {channels}"
            green_offset = abs(float(channels[1]) - 0.5 * (float(channels[0]) + float(channels[2])))
            assert green_offset < 0.02, f"green/magenta gel wash at {level} for {stock_id}: {channels}"
    mid = float(luma(out[1]))
    assert 0.14 < mid < 0.23, f"unexpected mid-grey for {stock_id}: {mid}"
    if not params["monochrome"]:
        mid_srgb = float(srgb_oetf(mid))
        assert 0.40 < mid_srgb < 0.55


def test_500t_and_250d_neutral_prepare_and_balance():
    """Stage 10E: V3/V4 use neutral scene-linear preparation (no CAT16 stock gel); balanced
    whites stay genuinely clean for both 500T and 250D while their stock characters stay distinct."""
    for stock_id, params in STOCKS.items():
        assert params["inputBalanceRGB"] == [1.0, 1.0, 1.0], stock_id
    mid = np.array([[0.18, 0.18, 0.18]])
    assert np.array_equal(pipeline_input("vision3_500t_2383", mid), mid)
    assert np.array_equal(pipeline_input("vision3_250d_2383", mid), mid)

    t_params = STOCKS["vision3_500t_2383"]
    d_params = STOCKS["vision3_250d_2383"]
    t_mid = point_transform(t_params, mid, width=4)[0]
    d_mid = point_transform(d_params, mid, width=4)[0]
    assert float(t_mid.max() - t_mid.min()) < 0.02, f"500T mid-grey cast: {t_mid}"
    assert float(d_mid.max() - d_mid.min()) < 0.02, f"250D mid-grey cast: {d_mid}"
    assert 0.14 < float(luma(t_mid)) < 0.19
    assert 0.14 < float(luma(d_mid)) < 0.19

    # Distinct stock character on colour patches (no collapsed generic profile).
    patches = np.array([[0.55, 0.35, 0.22], [0.15, 0.30, 0.60], [0.10, 0.45, 0.15]])
    t_out = point_transform(t_params, patches, width=4)
    d_out = point_transform(d_params, patches, width=4)
    assert float(np.max(np.abs(t_out - d_out))) > 1e-3

    # Deep shadows stay dense neutral (no warm-brown lifted haze, no neon blue shadows).
    lows = np.repeat(np.array([0.0, 0.002, 0.05])[:, None], 3, axis=1)
    t_low = point_transform(t_params, lows, width=8)
    assert float(luma(t_low[1])) < 0.004, f"500T deep shadow lifted: {t_low[1]}"
    assert float(t_low[1].max() - t_low[1].min()) < 0.002, f"500T shadow cast: {t_low[1]}"
    assert float(luma(t_low[2])) < 0.03, f"500T shadow haze at 0.05: {t_low[2]}"


def test_mid_grey_anchor_open():
    anchors = {
        "archival_faded_print": 0.200,
        "vision3_500t_2383": 0.1557,
        "vision3_250d_2383": 0.1558,
        "vision3_500t_3513": 0.1766,
        "kodak_portra_400": 0.195,
        "cinestill_800t": 0.186,
        "kodak_trix_400": 0.204,
        "fuji_pro_400h": 0.2059,
        "fuji_provia_100f": 0.184,
        "fuji_classic_neg": 0.176,
        "kodak_portra_800": 0.200,
    }
    for stock_id, anchor in anchors.items():
        out = point_transform(
            STOCKS[stock_id],
            pipeline_input(stock_id, np.array([[0.18, 0.18, 0.18]])),
            width=4,
        )
        mid = float(luma(out[0]))
        assert 0.14 < mid < 0.23, f"mid-grey collapsed/blew out for {stock_id}: {mid}"
        assert abs(mid - anchor) < 0.008, f"mid-grey drifted for {stock_id}: {mid} vs {anchor}"


def test_deep_shadow_dmax_bound():
    lows = np.repeat(np.array([0.0, 0.0005, 0.001, 0.0019, 0.002])[:, None], 3, axis=1)
    black_floor = {}
    for stock_id in PRIMARY_IDS:
        out = point_transform(STOCKS[stock_id], lows, width=8)
        assert np.all(np.isfinite(out))
        lums = luma(out)
        assert float(np.max(np.abs(np.diff(lums)))) < 5e-4, f"deep shadow step for {stock_id}: {lums}"
        black = float(lums[-1])
        black_floor[stock_id] = black
        if stock_id == "archival_faded_print":
            # Subtle fade lift: ~0.04-0.07 sRGB-ish (linear ~0.003-0.007), not milky pink > 0.15.
            assert 0.003 < black < 0.0075, f"faded print toe out of bounds: {black}"
            assert 0.04 <= float(srgb_oetf(black)) <= 0.075
        else:
            assert 0.001 < black < 0.0055, f"deep shadow D-max out of bounds for {stock_id}: {black}"
    assert black_floor["vision3_500t_2383"] < 0.0030
    for stock_id in (
        "vision3_500t_2383",
        "vision3_250d_2383",
        "vision3_500t_3513",
        "kodak_portra_400",
        "cinestill_800t",
        "kodak_trix_400",
    ):
        assert black_floor[stock_id] < 0.0042
    assert black_floor["archival_faded_print"] > black_floor["vision3_500t_2383"] * 2.0


def test_print_contrast_snap():
    min_snap = {
        "vision3_500t_2383": 8.0,
        "vision3_250d_2383": 8.0,
        "vision3_500t_3513": 6.5,
        "kodak_portra_400": 5.0,
        "cinestill_800t": 6.5,
        "kodak_trix_400": 9.0,
        "fuji_classic_neg": 8.5,
        "kodak_ektar_100": 8.5,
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
    # Faded archival stock stays gentler than clean 2383 while keeping a dense subtle-lift toe.
    assert snaps["archival_faded_print"] > 4.0
    assert snaps["archival_faded_print"] < snaps["vision3_500t_2383"] * 0.9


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

# ---------------------------------------------------------------------------
# Spectral V4 (Stage 10D) — NumPy mirror of SpectralFilmV4.metal
# ---------------------------------------------------------------------------

V4_BASE_CLOUD_SIGMA_UM = [1.65, 1.15, 0.85]
V4_CLOUD_SIZE_REFERENCE = 1.6
V4_CLOUD_CELL_FACTOR = 1.75
V4_CLUMP_RATIO = 3.3
V4_BINOMIAL_RESIDUAL = 0.245
V4_DIR_GAMMA_REFERENCE = 2.11
V4_DIR_COUPLER_REFERENCE = 0.85
V4_DIR_SIGMA_UM = 5.074
V4_DIR_TAIL_WEIGHT = 0.06
V4_DIR_TAIL_LAMBDA_FACTOR = 10.0
V4_SCATTER_FACTOR = 0.35
V4_SCATTER_MAX = 0.25
V4_BOUNCE_DECAY = 0.5
V4_SCATTER_CORE_UM = 2.0
V4_SCATTER_TAIL_UM = 9.0
V4_BOOST_GAIN = 28.0
V4_PROTECT_EV = 3.0
V4_PIXEL_UM_12MP = 8.9286
V4_GAUGE_LONG_EDGE = 4032.0
V4_TYPES_SWIFT = REPO_ROOT / "Sources" / "FilmEngine" / "SpectralV3" / "SpectralFilmV3Types.swift"

V4_SWIFT_CONSTANTS = {
    "baseCloudSigmaUM": V4_BASE_CLOUD_SIGMA_UM,
    "cloudSizeReference": V4_CLOUD_SIZE_REFERENCE,
    "cloudCellFactor": V4_CLOUD_CELL_FACTOR,
    "clumpRatio": V4_CLUMP_RATIO,
    "binomialResidual": V4_BINOMIAL_RESIDUAL,
    "dirGammaReference": V4_DIR_GAMMA_REFERENCE,
    "dirCouplerReference": V4_DIR_COUPLER_REFERENCE,
    "dirSigmaUM": V4_DIR_SIGMA_UM,
    "dirTailWeight": V4_DIR_TAIL_WEIGHT,
    "dirTailLambdaFactor": V4_DIR_TAIL_LAMBDA_FACTOR,
    "scatterFactor": V4_SCATTER_FACTOR,
    "scatterMax": V4_SCATTER_MAX,
    "bounceDecay": V4_BOUNCE_DECAY,
    "scatterCoreUM": V4_SCATTER_CORE_UM,
    "scatterTailUM": V4_SCATTER_TAIL_UM,
    "boostGain": V4_BOOST_GAIN,
    "protectEV": V4_PROTECT_EV,
    "pixelUM12MP": V4_PIXEL_UM_12MP,
    "gaugeLongEdge": V4_GAUGE_LONG_EDGE,
}


def parse_swift_v4_constants(path: Path = V4_TYPES_SWIFT) -> dict:
    text = path.read_text(encoding="utf-8")
    start = text.find("enum SpectralV4Math")
    assert start >= 0, "SpectralV4Math enum missing"
    body = text[start:]
    parsed: dict = {}
    for name, raw in re.findall(r"static let (\w+): Float = ([0-9.eE+-]+)\s*$", body, flags=re.M):
        parsed[name] = float(raw)
    array_match = re.search(r"static let baseCloudSigmaUM: \[Float\] = \[([^\]]+)\]", body)
    assert array_match is not None, "baseCloudSigmaUM missing"
    parsed["baseCloudSigmaUM"] = [float(p.strip()) for p in array_match.group(1).split(",")]
    return parsed


def v4_pixel_size_um(long_edge: int) -> float:
    gauge = max(max(int(long_edge), 1) / V4_GAUGE_LONG_EDGE, 1.0)
    return V4_PIXEL_UM_12MP / gauge


def v4_square_pixel_transfer(sigma_um: float, pixel_um: float) -> float:
    p = max(float(pixel_um), 1e-9)
    sigma = max(float(sigma_um), 1e-9)
    z = p / (2.0 * sigma)
    if z < 1e-4:
        t1d = (1.0 / (2.0 * math.sqrt(math.pi) * sigma)) * (1.0 - z * z / 6.0)
    else:
        t1d = (1.0 / p) * max(
            0.0, math.erf(z) - (1.0 - math.exp(-z * z)) / (math.sqrt(math.pi) * z)
        )
    return t1d * t1d


def v4_pixel_std_scale(cloud_sigma_um: float, pixel_um: float) -> float:
    t_ref = v4_square_pixel_transfer(cloud_sigma_um, V4_PIXEL_UM_12MP)
    t_cur = v4_square_pixel_transfer(cloud_sigma_um, max(float(pixel_um), 1e-3))
    if t_ref <= 1e-18:
        return 1.0
    return math.sqrt(max(t_cur / t_ref, 0.0))


def v4_spatial_dir_kernel_moments(sigma_px: float, tail_weight: float, tail_lambda_px: float):
    sigma = max(float(sigma_px), 0.1)
    lam = max(float(tail_lambda_px), 0.25)
    g_radius = max(1, int(math.ceil(3.0 * sigma)))
    e_radius = max(1, int(math.ceil(6.0 * lam)))
    radius = max(g_radius, e_radius)
    g = np.array([math.exp(-0.5 * (k / sigma) ** 2) for k in range(-g_radius, g_radius + 1)])
    g = g / g.sum()
    a = math.exp(-1.0 / lam)
    e = np.array([a ** abs(k) for k in range(-e_radius, e_radius + 1)])
    e = e / e.sum()
    h = np.zeros(2 * radius + 1)
    tw = min(max(float(tail_weight), 0.0), 1.0)
    for k in range(-radius, radius + 1):
        gv = g[k + g_radius] if abs(k) <= g_radius else 0.0
        ev = e[k + e_radius] if abs(k) <= e_radius else 0.0
        h[k + radius] = (1.0 - tw) * gv + tw * ev
    return float(h[radius] ** 2), float(np.sum(h * h) ** 2)


def v4_params(params: dict) -> dict:
    size_scale = min(max(params["grainDyeCloudSize"] / V4_CLOUD_SIZE_REFERENCE, 0.5), 2.5)
    cloud = [float(c) * size_scale for c in V4_BASE_CLOUD_SIGMA_UM]
    if params["monochrome"] or params["couplerStrength"] <= 0:
        gamma = 0.0
    else:
        gamma = min(
            max(V4_DIR_GAMMA_REFERENCE * params["couplerStrength"] / V4_DIR_COUPLER_REFERENCE, 0.0),
            4.0,
        )
    scatter = min(max(V4_SCATTER_FACTOR * max(params["halationStrength"], 0.0), 0.0), V4_SCATTER_MAX)
    return {
        "monochrome": bool(params["monochrome"]),
        "grainSigma": min(max(params["grainSigma"], 0.0), 0.08),
        "cloudSigmaUM": cloud,
        "clumpRatio": V4_CLUMP_RATIO,
        "binomialResidual": V4_BINOMIAL_RESIDUAL,
        "spatialDirGamma": gamma,
        "spatialDirSigmaUM": V4_DIR_SIGMA_UM,
        "spatialDirTailWeight": V4_DIR_TAIL_WEIGHT,
        "scatterAmount": scatter,
        "bounceDecay": V4_BOUNCE_DECAY,
    }


def v4_make_uniforms(
    params: dict,
    v4: dict,
    width: int,
    height: int,
    seed: int = 0,
    grain_enabled: bool = True,
    grain_scale: float = 1.0,
    halation_scale: float = 1.0,
    halation_strength: float | None = None,
    preview: bool = False,
) -> dict:
    safe_w = max(int(width), 1)
    safe_h = max(int(height), 1)
    pixel_um = v4_pixel_size_um(max(safe_w, safe_h))
    safe_grain_scale = max(grain_scale, 0.0) if math.isfinite(grain_scale) else 0.0
    grain_sigma = max(v4["grainSigma"], 0.0) * safe_grain_scale
    cloud = [c if (math.isfinite(c) and c > 0) else 1.0 for c in v4["cloudSigmaUM"]]
    while len(cloud) < 3:
        cloud.append(1.0)
    cloud = cloud[:3]
    std_scale = [v4_pixel_std_scale(c, pixel_um) for c in cloud]
    spatial_dir_on = (not v4["monochrome"]) and v4["spatialDirGamma"] > 0
    tail_weight_raw = min(max(v4["spatialDirTailWeight"], 0.0), 1.0)
    tail_on = spatial_dir_on and (not preview) and tail_weight_raw > 0
    dir_sigma_px = max(v4["spatialDirSigmaUM"] / max(pixel_um, 1e-3), 0.25)
    tail_lambda_px = dir_sigma_px * V4_DIR_TAIL_LAMBDA_FACTOR
    tail_weight = tail_weight_raw if tail_on else 0.0
    c0, c1 = v4_spatial_dir_kernel_moments(dir_sigma_px, tail_weight, tail_lambda_px)
    bounce_count = 2 if preview else 3
    decay = max(v4["bounceDecay"], 0.0) if math.isfinite(v4["bounceDecay"]) else 0.0
    raw = [decay ** index for index in range(bounce_count)]
    total = sum(raw)
    weights = [r / total for r in raw] if total > 0 else [1.0, 0.0, 0.0]
    while len(weights) < 3:
        weights.append(0.0)
    safe_halation_scale = max(halation_scale, 0.0) if math.isfinite(halation_scale) else 0.0
    scatter = min(max(v4["scatterAmount"] * safe_halation_scale, 0.0), 1.0)
    strength = max(params["halationStrength"] if halation_strength is None else halation_strength, 0.0)
    tint = list(params["halationTint"][:3]) + [1.0, 0.3, 0.07]
    flags = (
        (1 if v4["monochrome"] else 0)
        | (2 if (grain_enabled and grain_sigma > 0.0) else 0)
        | (4 if spatial_dir_on else 0)
        | (8 if tail_on else 0)
    )
    return {
        "dimensions": [safe_w, safe_h, int(seed) & 0xFFFFFFFF, flags],
        "grain": [grain_sigma, min(max(v4["binomialResidual"], 0.0), 1.0), max(v4["clumpRatio"], 1.0), 0.0],
        "grainCloudUM": [cloud[0], cloud[1], cloud[2], pixel_um],
        "grainStdScale": [std_scale[0], std_scale[1], std_scale[2], 0.0],
        "spatialDir": [max(v4["spatialDirGamma"], 0.0), dir_sigma_px, tail_weight, tail_lambda_px],
        "dirMoments": [c0, c1, 0.0, 0.0],
        "halation": [scatter, weights[0], weights[1], weights[2]],
        "halationLook": [strength, tint[0], tint[1], tint[2]],
    }


V4_PYRAMID_THRESHOLD_PIXELS = 16_000_000


def v4_pyramid_scale(width: int, height: int) -> int:
    pixels = max(int(width), 1) * max(int(height), 1)
    return 2 if pixels > V4_PYRAMID_THRESHOLD_PIXELS else 1


def v4_downsampled_size(width: int, height: int, scale: int) -> tuple[int, int]:
    s = max(int(scale), 1)
    return (max((max(int(width), 1) + s - 1) // s, 1), max((max(int(height), 1) + s - 1) // s, 1))


def _box_downsample(values, scale: int):
    """2x2 (or scale x scale) edge-clamped box downsample mirroring spectralV4DownsampleRGBKernel."""
    arr = np.asarray(values, dtype=np.float64)
    s = max(int(scale), 1)
    if s == 1:
        return arr
    h, w = arr.shape[0], arr.shape[1]
    out_h = max((h + s - 1) // s, 1)
    out_w = max((w + s - 1) // s, 1)
    ys = np.minimum(np.arange(out_h * s), h - 1)
    xs = np.minimum(np.arange(out_w * s), w - 1)
    padded = arr[ys][:, xs]
    reshaped = padded.reshape((out_h, s, out_w, s) + arr.shape[2:])
    return reshaped.mean(axis=(1, 3))


def _bilinear_upsample(values, out_w: int, out_h: int):
    """Normalized linear-filter upsample mirroring Metal `sample(coord::normalized, clamp_to_edge)`."""
    arr = np.asarray(values, dtype=np.float64)
    in_h, in_w = arr.shape[0], arr.shape[1]
    if in_h == out_h and in_w == out_w:
        return arr
    ys = np.clip((np.arange(out_h) + 0.5) / out_h * in_h - 0.5, 0.0, in_h - 1.0)
    xs = np.clip((np.arange(out_w) + 0.5) / out_w * in_w - 0.5, 0.0, in_w - 1.0)
    y0 = np.floor(ys).astype(int)
    x0 = np.floor(xs).astype(int)
    y1 = np.minimum(y0 + 1, in_h - 1)
    x1 = np.minimum(x0 + 1, in_w - 1)
    fy = (ys - y0)[:, None]
    fx = (xs - x0)[None, :]
    extra = (1,) * (arr.ndim - 2)
    fy = fy.reshape(fy.shape + extra)
    fx = fx.reshape(fx.shape + extra)
    v00 = arr[y0][:, x0]
    v10 = arr[y0][:, x1]
    v01 = arr[y1][:, x0]
    v11 = arr[y1][:, x1]
    top = v00 * (1.0 - fx) + v10 * fx
    bottom = v01 * (1.0 - fx) + v11 * fx
    return top * (1.0 - fy) + bottom * fy


def v4_halation_excess(scene_rgb, threshold: float, scale: int = 1):
    scene = np.maximum(sanitize(scene_rgb), 0.0)
    thr = max(float(threshold), 1e-4)
    raw = np.maximum(luma(scene) - thr, 0.0)
    protect = thr * (2.0 ** V4_PROTECT_EV - 1.0)
    knee = max(protect / (V4_BOOST_GAIN - 1.0), 1e-6)
    boosted = sanitize(raw + protect * (1.0 - np.exp(-raw / knee)))
    if scale > 1:
        boosted = _box_downsample(boosted, scale)
    return boosted


def dir_filter_axis(image: np.ndarray, param: float, axis: int, mode: int) -> np.ndarray:
    param = max(float(param), 0.1)
    if mode == 1:
        lam = max(param, 0.25)
        radius = max(1, min(192, int(math.ceil(6.0 * lam))))
        decay = math.exp(-1.0 / lam)
        weights = [decay ** abs(k) for k in range(-radius, radius + 1)]
    else:
        sigma = param
        radius = max(1, min(192, int(math.ceil(3.0 * sigma))))
        weights = [math.exp(-0.5 * (k / sigma) ** 2) for k in range(-radius, radius + 1)]
    weight_sum = sum(weights)
    length = image.shape[axis]
    coords = np.arange(length)
    total = np.zeros_like(image, dtype=np.float64)
    for k, weight in zip(range(-radius, radius + 1), weights):
        idx = np.clip(coords + k, 0, length - 1)
        total += weight * np.take(image, idx, axis=axis)
    return sanitize(total / max(weight_sum, 1e-6))


def v4_dir_filter_image(image: np.ndarray, v4u: dict, scale: int = 1):
    sigma = v4u["spatialDir"][1]
    lam = v4u["spatialDir"][3]
    has_tail = (v4u["dimensions"][3] & 8) != 0
    if scale > 1:
        out_h, out_w = image.shape[0], image.shape[1]
        reduced = _box_downsample(image, scale)
        sigma_r = max(sigma / float(scale), 0.25)
        lam_r = max(lam / float(scale), 0.25)
        g = dir_filter_axis(dir_filter_axis(reduced, sigma_r, 0, 0), sigma_r, 1, 0)
        gauss = _bilinear_upsample(g, out_w, out_h)
        tail = None
        if has_tail:
            t = dir_filter_axis(dir_filter_axis(reduced, lam_r, 0, 1), lam_r, 1, 1)
            tail = _bilinear_upsample(t, out_w, out_h)
        return gauss, tail
    gauss = dir_filter_axis(dir_filter_axis(image, sigma, 0, 0), sigma, 1, 0)
    tail = None
    if has_tail:
        tail = dir_filter_axis(dir_filter_axis(image, lam, 0, 1), lam, 1, 1)
    return gauss, tail


def v4_halation_composite(
    scene_rgb,
    params: dict,
    width: int,
    strength: float | None = None,
    preview: bool = False,
    scatter_amount: float | None = None,
    scale: int = 1,
):
    scene = np.maximum(sanitize(scene_rgb), 0.0)
    full_h, full_w = scene.shape[0], scene.shape[1]
    v4 = v4_params(params)
    u = v4_make_uniforms(
        params, v4, width, scene.shape[0], halation_strength=strength, preview=preview
    )
    h_strength = u["halationLook"][0]
    if h_strength <= 0.0:
        return scene
    excess = v4_halation_excess(scene, params["halationThreshold"], scale=scale)
    wide_sigma = max(params["halationRadiusWide"] * float(width), 0.35) / float(scale)
    core_sigma = max(params["halationRadiusCore"] * float(width), 0.25) / float(scale)

    def blur_gauss(img, sigma):
        return gaussian_blur_axis(gaussian_blur_axis(img, sigma, 1), sigma, 0)

    b1 = blur_gauss(excess, wide_sigma)
    b2 = blur_gauss(b1, wide_sigma)
    b3 = blur_gauss(b2, wide_sigma)
    c1 = blur_gauss(excess, core_sigma)
    w1, w2, w3 = u["halation"][1:4]
    wide = w1 * b1 + w2 * b2 + w3 * b3
    halo = 0.70 * wide + 0.30 * c1
    pixel_um = u["grainCloudUM"][3]
    scatter_core_sigma = max(V4_SCATTER_CORE_UM / max(pixel_um, 1e-3) / float(scale), 0.3)
    scatter_tail_sigma = max(V4_SCATTER_TAIL_UM / max(pixel_um, 1e-3) / float(scale), 0.3)

    def blur_rgb(img, sigma):
        return dir_filter_axis(dir_filter_axis(img, sigma, 0, 0), sigma, 1, 0)

    if scale > 1:
        reduced_scene = _box_downsample(scene, scale)
        scatter_blur = 0.5 * blur_rgb(reduced_scene, scatter_core_sigma) + 0.5 * blur_rgb(
            reduced_scene, scatter_tail_sigma
        )
        scatter_blur = _bilinear_upsample(scatter_blur, full_w, full_h)
        halo = _bilinear_upsample(halo, full_w, full_h)
    else:
        scatter_blur = 0.5 * blur_rgb(scene, scatter_core_sigma) + 0.5 * blur_rgb(
            scene, scatter_tail_sigma
        )
    s = u["halation"][0] if scatter_amount is None else scatter_amount
    veiled = scene * (1.0 - s) + scatter_blur * s
    tint = np.maximum(np.asarray(u["halationLook"][1:4], dtype=np.float64), 0.0)
    out = veiled + (h_strength * np.maximum(halo, 0.0))[..., None] * tint
    return np.clip(sanitize(out), 0.0, 65504.0)


def v4_grain_field(v4u: dict, width: int, height: int) -> np.ndarray:
    seed = v4u["dimensions"][2]
    flags = v4u["dimensions"][3]
    mono = (flags & 1) != 0
    pixel_um = max(v4u["grainCloudUM"][3], 1e-3)
    clump_ratio = max(v4u["grain"][2], 1.0)
    xs = np.arange(width, dtype=np.uint64)[None, :]
    ys = np.arange(height, dtype=np.uint64)[:, None]
    px = xs.astype(np.float64)
    py = ys.astype(np.float64)
    norm = 1.0 / math.sqrt(1.25)
    channels = []
    for channel in range(3):
        if mono and channel > 0:
            break
        sigma_um = max(v4u["grainCloudUM"][channel], 1e-3)
        cell = max(sigma_um / pixel_um * V4_CLOUD_CELL_FACTOR, 0.05)
        fine = cloud_noise(seed, px / cell, py / cell, channel)
        clump_cell = cell * clump_ratio
        clump = cloud_noise(seed, px / clump_cell, py / clump_cell, channel + 3)
        channels.append((fine + 0.5 * clump) * norm)
    if mono:
        return np.repeat(channels[0][..., None], 3, axis=-1)
    return np.stack(channels, axis=-1)


def v4_grain_encode_uniform(
    linear_rgb: np.ndarray, v4u: dict, dir_gauss=None, dir_tail=None, scale: int = 1
) -> np.ndarray:
    height, width, _ = linear_rgb.shape
    linear = np.clip(sanitize(linear_rgb), 0.0, 1.0)
    flags = v4u["dimensions"][3]
    mono = (flags & 1) != 0
    grain_on = (flags & 2) != 0
    spatial_dir = (flags & 4) != 0
    use_tail = (flags & 8) != 0
    if grain_on and v4u["grain"][0] > 0.0:
        luma_img = luma(linear)
        toe_gate = smoothstep(0.0015, 0.035, luma_img)
        spec_gate = 1.0 - smoothstep(0.82, 1.0, luma_img)
        p = np.clip(luma_img, 0.0, 1.0)
        r = min(max(v4u["grain"][1], 0.0), 1.0)
        variance = p * (1.0 - p) + r * p * p
        variance_mid = 0.18 * 0.82 + r * 0.18 * 0.18
        density_factor = np.sqrt(np.maximum(variance, 0.0) / max(variance_mid, 1e-6))
        gate = toe_gate * spec_gate * density_factor
        delta = sanitize(v4_grain_field(v4u, width, height))
        if mono:
            delta = np.repeat(delta[..., :1], 3, axis=-1)
        if spatial_dir:
            if dir_gauss is None:
                dir_gauss, dir_tail = v4_dir_filter_image(delta, v4u, scale=scale)
            kernel = sanitize(dir_gauss)
            if use_tail:
                if dir_tail is None:
                    raise ValueError("dir_tail required when the exponential tail is enabled")
                tail_weight = min(max(v4u["spatialDir"][2], 0.0), 1.0)
                kernel = (1.0 - tail_weight) * kernel + tail_weight * sanitize(dir_tail)
            delta_d = np.maximum(-np.log10(np.clip(luma_img, 1e-4, 1.0)), 0.0)
            gamma = max(v4u["spatialDir"][0], 0.0)
            alpha = (gamma * delta_d) / (1.0 + gamma * delta_d)
            delta = delta - alpha[..., None] * kernel
        if mono:
            std_scale = np.full(3, v4u["grainStdScale"][0])
        else:
            std_scale = np.maximum(np.asarray(v4u["grainStdScale"][:3], dtype=np.float64), 0.0)
        sigma = max(v4u["grain"][0], 0.0) * gate[..., None] * std_scale
        linear = np.clip(linear + delta * sigma, 0.0, 1.0)
        if mono:
            linear = np.repeat(luma(linear)[..., None], 3, axis=-1)
    return np.clip(sanitize(srgb_oetf(linear)), 0.0, 1.0)


# ---------------------------------------------------------------------------
# Spectral V4 tests
# ---------------------------------------------------------------------------


def test_v4_constants_match_swift():
    parsed = parse_swift_v4_constants()
    assert set(parsed) == set(V4_SWIFT_CONSTANTS), (
        f"V4 constant key mismatch: {set(parsed) ^ set(V4_SWIFT_CONSTANTS)}"
    )
    for name, expected in V4_SWIFT_CONSTANTS.items():
        actual = parsed[name]
        if isinstance(expected, list):
            assert len(actual) == len(expected)
            for a, b in zip(actual, expected):
                assert a == pytest.approx(b, abs=1e-9)
        else:
            assert actual == pytest.approx(expected, abs=1e-9), f"{name}: {actual} vs {expected}"
    text = V4_TYPES_SWIFT.read_text(encoding="utf-8")
    threshold = re.search(r"static let pyramidThresholdPixels = ([\d_]+)", text)
    assert threshold is not None, "pyramidThresholdPixels missing"
    assert int(threshold.group(1).replace("_", "")) == V4_PYRAMID_THRESHOLD_PIXELS


def test_v4_uniform_derivation_matches_contract():
    stock = STOCKS["vision3_500t_2383"]
    v4 = v4_params(stock)
    assert v4["cloudSigmaUM"] == pytest.approx([1.65, 1.15, 0.85])
    assert v4["spatialDirGamma"] == pytest.approx(2.11)
    assert v4["scatterAmount"] == pytest.approx(min(V4_SCATTER_MAX, V4_SCATTER_FACTOR * 0.55))
    assert v4["binomialResidual"] == pytest.approx(0.245)

    # 12 MP gauge (4032 px): 8.9286 um/px, unit std scale; 48 MP (8064 px): 4.4643 um/px.
    u12 = v4_make_uniforms(stock, v4, 4032, 16, seed=7, preview=False)
    u48 = v4_make_uniforms(stock, v4, 8064, 16, seed=7, preview=False)
    assert u12["grainCloudUM"][3] == pytest.approx(8.9286, rel=1e-4)
    assert u48["grainCloudUM"][3] == pytest.approx(4.4643, rel=1e-4)
    for channel in range(3):
        assert u12["grainStdScale"][channel] == pytest.approx(1.0, abs=1e-4)
        assert u48["grainStdScale"][channel] > 1.15
    # The finer blue cloud (0.85 um) resolves proportionally more at 48 MP than red (1.65 um).
    assert u48["grainStdScale"][2] > u48["grainStdScale"][1] > u48["grainStdScale"][0] > 1.4
    assert u12["dimensions"][3] == 2 + 4 + 8  # grain + spatial DIR + exponential tail (colour stock)
    assert u12["halation"][1:4] == pytest.approx([0.5714, 0.2857, 0.1429], abs=1e-3)
    assert sum(u12["halation"][1:4]) == pytest.approx(1.0, abs=1e-6)
    assert u12["spatialDir"][1] == pytest.approx(5.074 / 8.9286, rel=1e-3)
    assert u12["spatialDir"][3] == pytest.approx(u12["spatialDir"][1] * 10.0, rel=1e-6)
    # Spatial-DIR kernel moments for the analytic variance factor.
    c0, c1 = u12["dirMoments"][:2]
    assert 0.3 < c0 < 0.8 and 0.1 < c1 < 0.4

    # Preview: 2 bounces (weights renormalized) and no exponential tail.
    preview = v4_make_uniforms(stock, v4, 1024, 16, seed=7, preview=True)
    assert preview["halation"][3] == 0.0
    assert preview["halation"][1:4] == pytest.approx([2.0 / 3.0, 1.0 / 3.0, 0.0], abs=1e-4)
    assert (preview["dimensions"][3] & 8) == 0
    assert preview["spatialDir"][2] == 0.0

    # Mono stock disables spatial DIR; high-DIR stock gets a larger gamma.
    trix_v4 = v4_params(STOCKS["kodak_trix_400"])
    assert trix_v4["spatialDirGamma"] == 0.0
    trix_u = v4_make_uniforms(STOCKS["kodak_trix_400"], trix_v4, 64, 64)
    assert (trix_u["dimensions"][3] & 4) == 0
    assert (trix_u["dimensions"][3] & 1) == 1
    cinestill_gamma = v4_params(STOCKS["cinestill_800t"])["spatialDirGamma"]
    portra_gamma = v4_params(STOCKS["kodak_portra_400"])["spatialDirGamma"]
    assert cinestill_gamma > v4["spatialDirGamma"] > portra_gamma > 0


def test_v4_grain_density_gates_and_disabled():
    stock = STOCKS["vision3_500t_2383"]
    v4 = v4_params(stock)
    width = 48
    height = 48
    u = v4_make_uniforms(stock, v4, width, height, seed=1234, grain_enabled=True)

    def encode(level: float):
        base = np.full((height, width, 3), level)
        return v4_grain_encode_uniform(base, u)

    mid = encode(0.18)
    shadow = encode(0.005)
    spec = encode(0.98)
    clip = encode(1.0)
    assert np.all(np.isfinite(mid)) and np.all(mid >= 0.0) and np.all(mid <= 1.0)
    mid_std = float(np.std(mid))
    assert 0.010 < mid_std < 0.030, f"V4 midtone grain out of range: {mid_std}"
    assert float(np.std(shadow)) < mid_std * 0.5
    assert float(np.std(spec)) < mid_std * 0.25
    assert float(np.std(clip)) < 1e-6

    clean_u = v4_make_uniforms(stock, v4, width, height, seed=1234, grain_enabled=False)
    clean = v4_grain_encode_uniform(np.full((height, width, 3), 0.18), clean_u)
    assert float(np.std(clean)) < 1e-9
    # Grain-disabled V4 encode is exactly the linear display input + sRGB OETF.
    assert np.allclose(clean, np.clip(srgb_oetf(np.full((height, width, 3), 0.18)), 0.0, 1.0), atol=1e-9)

    # Monochrome: identical channels and still grained.
    trix = STOCKS["kodak_trix_400"]
    trix_u = v4_make_uniforms(trix, v4_params(trix), width, height, seed=99, grain_enabled=True)
    mono = v4_grain_encode_uniform(np.full((height, width, 3), 0.18), trix_u)
    assert np.allclose(mono[..., 0], mono[..., 1], atol=1e-9)
    assert np.allclose(mono[..., 1], mono[..., 2], atol=1e-9)
    assert float(np.std(mono)) > 0.005


def test_v4_grain_resolution_invariance_48um_aperture():
    stock = STOCKS["vision3_500t_2383"]
    v4 = v4_params(stock)
    height = 64

    def aperture_rms(width: int):
        u = v4_make_uniforms(stock, v4, width, height, seed=321, grain_enabled=True)
        # Isolate the grain field (no spatial DIR) to test the physical transfer scaling.
        u["dimensions"][3] &= ~(4 | 8)
        linear = np.full((height, width, 3), 0.18)
        delta = sanitize(v4_grain_field(u, width, height))
        sigma = u["grain"][0] * np.asarray(u["grainStdScale"][:3], dtype=np.float64)
        per_pixel = float(np.std(delta[..., 0] * sigma[0]))
        # 48 um circular aperture (diameter 48 um) sampled at the pixel pitch.
        pixel_um = u["grainCloudUM"][3]
        radius_px = 24.0 / pixel_um
        yy, xx = np.mgrid[-int(math.ceil(radius_px)): int(math.ceil(radius_px)) + 1,
                          -int(math.ceil(radius_px)): int(math.ceil(radius_px)) + 1]
        disk = ((xx * xx + yy * yy) <= radius_px * radius_px).astype(np.float64)
        disk /= disk.sum()
        padded = np.zeros((height, width))
        padded[:, :] = delta[..., 0] * sigma[0]
        kernel = np.zeros_like(padded)
        kh, kw = disk.shape
        kernel[:kh, :kw] = disk
        kernel = np.roll(kernel, -(kh // 2), axis=0)
        kernel = np.roll(kernel, -(kw // 2), axis=1)
        blurred = np.real(np.fft.ifft2(np.fft.fft2(padded) * np.fft.fft2(kernel)))
        margin = 12
        aperture = float(np.std(blurred[margin:-margin, margin:-margin]))
        return per_pixel, aperture

    per_pixel_12, aperture_12 = aperture_rms(4032)
    per_pixel_48, aperture_48 = aperture_rms(8064)
    # Finer 48 MP pixels resolve more of the continuous grain field per pixel...
    assert per_pixel_48 / per_pixel_12 > 1.25, (per_pixel_12, per_pixel_48)
    assert per_pixel_48 / per_pixel_12 < 1.9
    # ...while the 48 um aperture RMS stays invariant across resolutions.
    assert 0.92 < (aperture_48 / aperture_12) < 1.08, (aperture_12, aperture_48)


def test_v4_spatial_dir_variance_factor_and_density_gate():
    stock = STOCKS["vision3_500t_2383"]
    v4 = v4_params(stock)
    width = 256
    height = 256
    u = v4_make_uniforms(stock, v4, width, height, seed=5)
    sigma = u["spatialDir"][1]
    lam = u["spatialDir"][3]
    tail_weight = u["spatialDir"][2]
    c0, c1 = u["dirMoments"][:2]
    assert c0 == pytest.approx(v4_spatial_dir_kernel_moments(sigma, tail_weight, lam)[0], rel=1e-9)

    rng = np.random.default_rng(123)
    white = rng.standard_normal((height, width, 3))
    gauss = dir_filter_axis(dir_filter_axis(white, sigma, 0, 0), sigma, 1, 0)
    tail = dir_filter_axis(dir_filter_axis(white, lam, 0, 1), lam, 1, 1)
    kernel = (1.0 - tail_weight) * gauss + tail_weight * tail
    margin = 48
    for alpha in (0.35, 0.65, 1.0):
        delta_out = white - alpha * kernel
        empirical = float(np.var(delta_out[margin:-margin, margin:-margin, 0]))
        analytic = 1.0 - 2.0 * alpha * c0 + alpha * alpha * c1
        assert empirical == pytest.approx(analytic, rel=0.12), (alpha, empirical, analytic)

    # Density gate: spatial DIR inhibits grain more in dense (dark) regions than in highlights.
    size = 64
    u64 = v4_make_uniforms(stock, v4, size, size, seed=42)
    u_off = dict(u64)
    u_off["dimensions"] = list(u64["dimensions"])
    u_off["dimensions"][3] = u64["dimensions"][3] & ~(4 | 8)

    def grain_std(level: float, uniforms: dict) -> float:
        return float(np.std(v4_grain_encode_uniform(np.full((size, size, 3), level), uniforms)))

    dark_on, dark_off = grain_std(0.05, u64), grain_std(0.05, u_off)
    bright_on, bright_off = grain_std(0.75, u64), grain_std(0.75, u_off)
    dark_ratio = dark_on / dark_off
    bright_ratio = bright_on / bright_off
    assert dark_ratio < bright_ratio - 0.05, (dark_ratio, bright_ratio)
    assert dark_ratio < 0.85


def test_v4_halation_boost_bounces_and_threshold():
    stock = STOCKS["vision3_500t_2383"]
    # Soft-knee highlight boost: zero below threshold, monotonic, slope 28 at threshold,
    # bounded addition of threshold * (2^protectEV - 1).
    levels = np.array([0.5, 0.99, 1.0, 1.001, 1.1, 1.5, 2.0, 4.0, 8.0, 30.0])
    boosted = np.array([
        float(v4_halation_excess(np.full((1, 1, 3), level), 1.0)[0, 0])
        for level in levels
    ])
    assert boosted[0] == 0.0 and boosted[1] == 0.0 and boosted[2] == 0.0
    assert np.all(np.diff(boosted[2:]) > 0.0)
    slope = (boosted[3] - boosted[2]) / (1.001 - 1.0)
    assert 25.0 < slope < 30.0, slope
    protect = 1.0 * (2.0 ** V4_PROTECT_EV - 1.0)
    raw30 = 30.0 - 1.0
    assert boosted[-1] == pytest.approx(raw30 + protect, rel=0.01)
    assert np.all(boosted <= np.maximum(levels - 1.0, 0.0) + protect + 1e-6)

    # Below threshold: composite is exact identity.
    dim = np.full((16, 16, 3), 0.99)
    assert np.allclose(v4_halation_composite(dim, stock, width=16), dim, atol=1e-9)

    # Bright impulse: warm R > G > B halo, energy conserved vs boosted excess.
    scene = np.zeros((32, 32, 3))
    scene[16, 16] = 4.0
    composed = v4_halation_composite(scene, stock, width=32)
    assert np.all(np.isfinite(composed))
    added = composed - scene
    total_added = added.sum(axis=(0, 1))
    assert total_added[0] > total_added[1] > total_added[2] > 0.0
    excess_energy = float(v4_halation_excess(scene, stock["halationThreshold"]).sum())
    expected = stock["halationStrength"] * excess_energy * np.asarray(stock["halationTint"][:3])
    assert np.allclose(total_added, expected, rtol=0.12, atol=1e-6)

    # Multi-bounce: each additional bounce broadens and lowers the peak, energy preserved.
    u = v4_make_uniforms(stock, v4_params(stock), 32, 32, preview=False)
    assert u["halation"][1] > u["halation"][2] > u["halation"][3] > 0.0
    excess = v4_halation_excess(scene, stock["halationThreshold"])
    wide_sigma = max(stock["halationRadiusWide"] * 32.0, 0.35)

    def blur_gauss(img, sigma):
        return gaussian_blur_axis(gaussian_blur_axis(img, sigma, 1), sigma, 0)

    b1 = blur_gauss(excess, wide_sigma)
    b2 = blur_gauss(b1, wide_sigma)
    b3 = blur_gauss(b2, wide_sigma)
    assert b1.max() > b2.max() > b3.max() > 0.0
    energy = float(excess.sum())
    assert float(b1.sum()) == pytest.approx(energy, rel=0.03)
    assert float(b2.sum()) == pytest.approx(energy, rel=0.03)
    assert float(b3.sum()) == pytest.approx(energy, rel=0.03)

    # Uniform bright scene: scatter blur preserves energy, so only the tinted halo is added.
    uniform_bright = np.full((16, 16, 3), 4.0)
    uniform_out = v4_halation_composite(uniform_bright, stock, width=16)
    uniform_added = uniform_out - uniform_bright
    assert np.allclose(uniform_added[..., 0], uniform_added[..., 0].mean(), atol=1e-5)

    # Extreme HDR / non-finite inputs stay finite and bounded.
    edge = np.array([[[0.0, 0.0, 0.0], [-1.0, 0.5, 0.0], [1e6, 1e6, 1e6], [float("nan"), 2.0, 2.0], [65504.0, 65504.0, 65504.0]]])
    edge_out = v4_halation_composite(np.repeat(edge, 8, axis=0), stock, width=8)
    assert np.all(np.isfinite(edge_out))
    assert np.all(edge_out >= 0.0) and np.all(edge_out <= 65504.0)

def test_v4_pyramid_scale_and_downsample_contract():
    assert v4_pyramid_scale(4032, 3024) == 1  # 12 MP -> full res
    assert v4_pyramid_scale(1024, 768) == 1
    assert v4_pyramid_scale(4032, 4032) == 2  # > 16 MP
    assert v4_pyramid_scale(4608, 6912) == 2  # 48 MP working frame from device log
    assert v4_pyramid_scale(5712, 4284) == 2  # 24 MP
    assert v4_downsampled_size(width=4608, height=6912, scale=2) == (2304, 3456)
    assert v4_downsampled_size(width=5, height=3, scale=2) == (3, 2)
    assert v4_downsampled_size(width=5, height=3, scale=1) == (5, 3)
    # Box downsample averages 2x2 blocks with edge clamp; bilinear upsample preserves constants.
    values = np.arange(16, dtype=np.float64).reshape(4, 4)
    down = _box_downsample(values, 2)
    assert np.allclose(down, [[2.5, 4.5], [10.5, 12.5]])
    assert np.allclose(_box_downsample(np.full((3, 5), 2.0), 2), 2.0)
    # Odd canvas (5x3 -> 3x2, like 24 MP 16:9 5712x3213 / 48 MP 1.85:1 8064x4359): ceil-divided
    # blocks with edge clamp (never floor-degenerates to 1x1 and drops the last row/column).
    odd = np.arange(15, dtype=np.float64).reshape(3, 5)
    assert np.allclose(
        _box_downsample(odd, 2),
        [[3.0, 5.0, 6.5], [10.5, 12.5, 14.0]],
    )
    up = _bilinear_upsample(down, 4, 4)
    assert up.shape == (4, 4)
    assert np.allclose(_bilinear_upsample(np.full((2, 2), 3.0), 4, 4), 3.0)
    assert float(up.mean()) == pytest.approx(float(down.mean()), rel=1e-9)


def test_v4_half_res_pyramid_preserves_halo_and_dir_physics():
    stock = STOCKS["vision3_500t_2383"]
    v4 = v4_params(stock)
    # Halation: impulse -> total added energy (halo + scatter) preserved within 8% at scale 2.
    scene = np.zeros((48, 48, 3))
    scene[24, 24] = 4.0
    full = v4_halation_composite(scene, stock, width=48, scale=1)
    half = v4_halation_composite(scene, stock, width=48, scale=2)
    added_full = (full - scene).sum(axis=(0, 1))
    added_half = (half - scene).sum(axis=(0, 1))
    assert np.all(added_half > 0.0)
    assert added_half[0] > added_half[1] > added_half[2]
    assert np.allclose(added_half, added_full, rtol=0.08, atol=1e-6)
    # Halo energy is conserved and the warm tint ordering survives the half-res pyramid (the
    # single-pixel impulse peak is naturally lower after the 2x2 excess box-average; on real
    # 24/48 MP canvases the halo sigma is 30–65 px, far wider than the 2 px box).
    assert np.all(added_half <= added_full * 1.02 + 1e-6)

    # Spatial DIR: the half-res inhibition map preserves the dense-region grain reduction.
    # Uniforms are built at the real 48 MP / 4608 px export gauges (pixel pitch 4.46 / 7.82 um);
    # the compact 48x48 test image only bounds the FFT-free Python compute.
    width = 48
    height = 48
    for gauge_width, max_ratio in ((8064, 1.15), (4608, 1.35)):
        u = v4_make_uniforms(stock, v4, gauge_width, gauge_width, seed=42)
        u_off = dict(u)
        u_off["dimensions"] = list(u["dimensions"])
        u_off["dimensions"][3] = u["dimensions"][3] & ~(4 | 8)

        def encode(level: float, uniforms: dict, scale: int) -> np.ndarray:
            return v4_grain_encode_uniform(np.full((height, width, 3), level), uniforms, scale=scale)

        for level in (0.05, 0.18, 0.75):
            ref = encode(level, u, 1)
            pyr = encode(level, u, 2)
            assert np.all(np.isfinite(pyr))
            assert np.all(pyr >= 0.0) and np.all(pyr <= 1.0)
            ref_std = float(np.std(ref))
            pyr_std = float(np.std(pyr))
            assert 0.75 < (pyr_std / max(ref_std, 1e-9)) < max_ratio, (
                gauge_width,
                level,
                ref_std,
                pyr_std,
            )
        dark_ratio_pyr = float(np.std(encode(0.05, u, 2))) / float(np.std(encode(0.05, u_off, 2)))
        dark_ratio_full = float(np.std(encode(0.05, u, 1))) / float(np.std(encode(0.05, u_off, 1)))
        assert dark_ratio_pyr < 0.95, (gauge_width, dark_ratio_pyr)
        assert abs(dark_ratio_pyr - dark_ratio_full) < 0.2, (gauge_width, dark_ratio_pyr, dark_ratio_full)

# ---------------------------------------------------------------------------
# Stage 10E — 3D color science: ABI, explicit 23-stock profiles, separation,
# monochrome purity and deep-shadow safety
# ---------------------------------------------------------------------------


def test_abi_uniform_fields_and_row_sums():
    sample = make_uniforms(STOCKS["vision3_500t_2383"], 64, 64)
    expected_keys = {
        "dimensions", "exposure", "negCurve", "negRange", "couplerRow0", "couplerRow1",
        "couplerRow2", "printTone", "printRange", "printLook", "halation", "halationTint",
        "grain", "display", "specMatrixRow0", "specMatrixRow1", "specMatrixRow2", "process",
        "hueShiftA", "hueShiftB", "hueSatA", "hueSatB", "satTone", "shadowTintAB",
        "midTintAB", "highTintAB",
    }
    assert set(sample) == expected_keys
    assert sample["process"][0] == 0
    for stock_id, params in STOCKS.items():
        assert params["processType"] in (0, 1, 2, 3)
        if params["monochrome"]:
            assert params["processType"] == 3
            assert sum(params["specMatrixRow0"]) == pytest.approx(1.0, abs=1e-4), stock_id
            assert params["specMatrixRow1"] == [0.0, 0.0, 0.0]
            assert params["specMatrixRow2"] == [0.0, 0.0, 0.0]
        else:
            for row_key in ("specMatrixRow0", "specMatrixRow1", "specMatrixRow2"):
                assert sum(params[row_key]) == pytest.approx(1.0, abs=1e-4), (stock_id, row_key)
        assert len(params["hueShift"]) == 6
        assert len(params["hueSat"]) == 6
        assert len(params["shadowTintAB"]) == 2
        assert len(params["midTintAB"]) == 2
        assert len(params["highTintAB"]) == 2


def test_all_23_stocks_explicit_distinct_and_process_matched():
    assert len(STOCKS) == 23
    assert len(PRIMARY_IDS) == 23
    fingerprints = {json.dumps(params, sort_keys=True) for params in STOCKS.values()}
    assert len(fingerprints) == 23, "generic fallback collapsed distinct stocks"
    for stock_id, params in STOCKS.items():
        path = FILM_STOCKS_DIR / f"{stock_id}.json"
        if not path.exists():
            path = FILM_STOCKS_DIR / "catalog" / f"{stock_id}.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        if data.get("monochrome") is True or data.get("processType") == "blackAndWhite":
            expected = 3
        elif data.get("processType") == "e6Slide":
            expected = 2
        elif stock_id.startswith("vision3_") or stock_id.startswith("kodak_vision3_") or stock_id.startswith("archival_"):
            expected = 0  # ECN-2 cinema / archival print (legacy JSONs omit processType; 50D is ECN-2)
        elif data.get("processType") == "colorNegative":
            expected = 1
        else:
            expected = 0
        assert params["processType"] == expected, (stock_id, params["processType"], expected)
        assert params["monochrome"] == (expected == 3), stock_id


def test_process_specific_stock_separation():
    mid = np.array([[0.18, 0.18, 0.18]])

    def mid_luma(params):
        return float(luma(point_transform(params, mid, width=4)[0]))

    def contrast_ratio(params):
        out = point_transform(params, np.array([[0.05] * 3, [0.18] * 3]), width=4)
        lum = luma(out)
        return float(lum[1] / max(lum[0], 1e-9))

    # Classic Neg: cyan-teal cooler shadows, amber-copper warmer highlights, steeper than Pro 400H.
    cn = STOCKS["fuji_classic_neg"]
    shadow = point_transform(cn, np.array([[0.04] * 3]), width=4)[0]
    highlight = point_transform(cn, np.array([[0.8] * 3]), width=4)[0]
    assert shadow[2] > shadow[0] + 0.002, f"Classic Neg shadow not cyan-teal: {shadow}"
    assert highlight[0] > highlight[2] + 0.02, f"Classic Neg highlight not amber-copper: {highlight}"
    assert (highlight[0] - highlight[2]) - (shadow[0] - shadow[2]) > 0.03
    assert contrast_ratio(cn) > contrast_ratio(STOCKS["fuji_pro_400h"]) * 1.4

    # Pro 400H mid-grey is brighter/more open than Provia 100F and Classic Neg.
    assert mid_luma(STOCKS["fuji_pro_400h"]) > mid_luma(STOCKS["fuji_provia_100f"]) + 0.01
    assert mid_luma(STOCKS["fuji_pro_400h"]) > mid_luma(STOCKS["fuji_classic_neg"]) + 0.015

    # Portra 800 is luminous and warmer on skin/yellows than Pro 400H.
    p800 = STOCKS["kodak_portra_800"]
    p400h = STOCKS["fuji_pro_400h"]
    assert 0.18 <= mid_luma(p800) <= 0.215
    skin = np.array([[0.55, 0.38, 0.28]])
    yellow = np.array([[0.60, 0.50, 0.15]])
    s800 = point_transform(p800, skin, width=4)[0]
    s400h = point_transform(p400h, skin, width=4)[0]
    y800 = point_transform(p800, yellow, width=4)[0]
    y400h = point_transform(p400h, yellow, width=4)[0]
    assert (s800[0] - s800[2]) > (s400h[0] - s400h[2]) + 0.01
    assert (y800[0] - y800[2]) > (y400h[0] - y400h[2]) + 0.02

    # Velvia 50 > Provia 100F > Classic Chrome on red/green/blue primaries.
    primaries = np.array([[0.60, 0.10, 0.08], [0.08, 0.50, 0.10], [0.08, 0.12, 0.60]])

    def primary_saturation(params):
        out = point_transform(params, primaries, width=4)
        return float((out.max(axis=1) - out.min(axis=1)).mean())

    assert primary_saturation(STOCKS["fuji_velvia_50"]) > primary_saturation(STOCKS["fuji_provia_100f"]) + 0.03
    assert primary_saturation(STOCKS["fuji_provia_100f"]) > primary_saturation(STOCKS["fuji_classic_chrome"]) + 0.2

    # Archival Faded Print black floor gently lifted (~0.04-0.07 sRGB-ish), not milky pink.
    arch = point_transform(STOCKS["archival_faded_print"], np.array([[0.002] * 3]), width=4)[0]
    arch_luma = float(luma(arch))
    assert 0.04 <= float(srgb_oetf(arch_luma)) <= 0.075, f"archival fade floor: {srgb_oetf(arch_luma)}"
    assert float(arch.max() - arch.min()) < 0.01, f"archival fade is pink/milky: {arch}"


@pytest.mark.parametrize("stock_id", [sid for sid, p in STOCKS.items() if p["monochrome"]])
def test_monochrome_purity_all_bw_stocks(stock_id):
    params = STOCKS[stock_id]
    inputs = np.array(
        [
            [0.80, 0.05, 0.05],
            [0.05, 0.80, 0.05],
            [0.05, 0.05, 0.80],
            [0.90, 0.50, 0.10],
            [0.02, 0.20, 0.70],
        ]
    )
    out = point_transform(params, inputs, width=8)
    assert np.all(np.isfinite(out))
    assert float((out.max(axis=1) - out.min(axis=1)).max()) < 1e-4
    # Grain encode on monochrome must stay strictly achromatic too.
    u = make_uniforms(params, 8, 4, seed=7, grain_enabled=True)
    encoded = grain_encode_uniform(np.full((4, 8, 3), 0.18), u)
    assert float((encoded.max(axis=-1) - encoded.min(axis=-1)).max()) < 1e-4


def test_noisy_dark_shadows_never_explode_blue():
    noisy = np.array(
        [
            [0.0005, 0.001, 0.004],
            [0.001, 0.0005, 0.004],
            [0.004, 0.001, 0.0005],
            [0.0005, 0.004, 0.001],
            [0.004, 0.0005, 0.001],
        ]
    )
    for stock_id, params in STOCKS.items():
        out = point_transform(params, noisy, width=4)
        assert np.all(np.isfinite(out)), stock_id
        assert np.all(out >= 0.0) and np.all(out <= 1.0), stock_id
        spread = float((out.max(axis=1) - out.min(axis=1)).max())
        assert spread < 0.005, f"{stock_id} noisy dark shadow chroma exploded: {spread}"
        assert float(out.max()) < 0.02, f"{stock_id} noisy dark shadow lifted: {out.max()}"


def test_hue_sector_weights_sum_to_one_and_neutral_invariant():
    # With shift = 1 at every anchor, the blended shift equals the weight sum (must be 1 everywhere).
    for h in np.linspace(0.0, TWO_PI, 181, endpoint=False):
        dh, hs = hue_shift_and_sat(
            float(h),
            [1.0, 1.0, 1.0, 1.0],
            [1.0, 1.0, 0.0, 0.0],
            [1.0, 1.0, 1.0, 1.0],
            [1.0, 1.0, 0.0, 0.0],
        )
        assert dh == pytest.approx(1.0, abs=1e-12)
        assert hs == pytest.approx(1.0, abs=1e-12)

    # Neutral (C == 0) is invariant under arbitrary hue rotation/saturation and matrix identity.
    neutral = np.array([[0.18, 0.18, 0.18]])
    for stock_id, params in STOCKS.items():
        if params["monochrome"]:
            continue
        p = dict(
            params,
            hueShift=[0.4, -0.3, 0.2, -0.1, 0.5, -0.4],
            hueSat=[1.5] * 6,
            shadowTintAB=[0.0, 0.0],
            midTintAB=[0.0, 0.0],
            highTintAB=[0.0, 0.0],
            specMatrixRow0=[1.0, 0.0, 0.0],
            specMatrixRow1=[0.0, 1.0, 0.0],
            specMatrixRow2=[0.0, 0.0, 1.0],
            printFilterWarmth=0.0,
            printFilterTint=0.0,
        )
        out = point_transform(p, neutral, width=4)[0]
        assert float(out.max() - out.min()) < 2e-3, f"neutral not hue-invariant for {stock_id}: {out}"

    # Neutral deep-shadow chroma damping: luma identical, chroma monotonically damped below 0.015.
    p = STOCKS["vision3_250d_2383"]
    dark = np.array([[0.001, 0.001, 0.006], [0.003, 0.003, 0.010]])
    out = point_transform(p, dark, width=4)
    assert float(out[0].max() - out[0].min()) < 0.002


# ---------------------------------------------------------------------------
# Stage 11A — .cube LUT serialization, lattice integrity & contrast override
# ---------------------------------------------------------------------------


def test_contrast_override_scales_print_gamma_in_uniforms():
    params = STOCKS["fuji_classic_neg"]
    base = make_uniforms(params, 1089, 33, grain_enabled=False)
    boosted = make_uniforms(params, 1089, 33, grain_enabled=False, print_contrast=1.4)
    assert base["printTone"][2] == pytest.approx(params["printGamma"], abs=1e-12)
    assert boosted["printTone"][2] == pytest.approx(params["printGamma"] * 1.4, abs=1e-12)
    clamped_low = make_uniforms(params, 1089, 33, grain_enabled=False, print_contrast=0.01)
    clamped_high = make_uniforms(params, 1089, 33, grain_enabled=False, print_contrast=99.0)
    assert clamped_low["printTone"][2] == pytest.approx(params["printGamma"] * 0.25, abs=1e-12)
    assert clamped_high["printTone"][2] == pytest.approx(params["printGamma"] * 4.0, abs=1e-12)


def test_cube_lut_r_fastest_serialization_and_lattice_integrity():
    size = CUBE_LUT_SIZE
    assert size == 33 and CUBE_LUT_ENTRIES == 35937
    coords = np.linspace(0.0, 1.0, size, dtype=np.float64)
    b_grid, g_grid, r_grid = np.meshgrid(coords, coords, coords, indexing="ij")
    identity = np.stack([r_grid, g_grid, b_grid], axis=-1).reshape(-1, 3)
    assert identity.shape == (35937, 3)
    # R-fastest identity: row 1 advances R, row 33 advances G, row 1089 advances B.
    assert np.allclose(identity[0], [0.0, 0.0, 0.0])
    assert identity[1][0] > 0.0 and identity[1][1] == 0.0 and identity[1][2] == 0.0
    assert identity[33][1] > 0.0 and identity[33][0] == 0.0 and identity[33][2] == 0.0
    assert identity[1089][2] > 0.0 and identity[1089][0] == 0.0 and identity[1089][1] == 0.0

    # Full 33³ monochrome lattice: strictly achromatic and finite in [0, 1].
    mono = cube_lut_entries("kodak_trix_400", size=size)
    assert mono.shape == (35937, 3)
    assert np.all(np.isfinite(mono))
    assert float(mono.min()) >= 0.0 and float(mono.max()) <= 1.0
    assert float((mono.max(axis=1) - mono.min(axis=1)).max()) < 1e-12
    assert float(np.abs(mono - identity).max()) > 0.1  # not an identity pass-through

    text = serialize_cube_lut(mono, "kodak_trix_400", "rec709", size)
    lines = text.splitlines()
    assert lines[0] == "# Generated by CineGlass"
    assert lines[1] == "# Stock: kodak_trix_400 (kodak_trix_400) | Process: B&W | Space: sRGB/Rec.709"
    assert lines[2] == 'TITLE "CineGlass kodak_trix_400"'
    assert lines[3] == "LUT_3D_SIZE 33"
    assert lines[4] == "DOMAIN_MIN 0.000000 0.000000 0.000000"
    assert lines[5] == "DOMAIN_MAX 1.000000 1.000000 1.000000"
    rows = lines[6:]
    assert len(rows) == 35937
    parsed = np.array([[float(v) for v in row.split()] for row in rows], dtype=np.float64)
    assert np.allclose(parsed, mono, atol=1e-6)

    # R-fastest index mapping matches direct NumPy Stage 10E evaluations at lattice points.
    lattice = cube_lut_lattice_linear(size, "rec709")
    u_mono = make_uniforms(STOCKS["kodak_trix_400"], size * size, size, grain_enabled=False)
    for r, g, b in [(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 1), (32, 0, 0), (0, 32, 0), (0, 0, 32), (17, 9, 25)]:
        index = r + size * g + size * size * b
        direct = srgb_oetf(point_transform_uniform(lattice[index:index + 1], u_mono))[0]
        assert np.allclose(parsed[index], direct, atol=1e-6)

    # Color stocks: full 33³ finite/in-gamut, distinct non-identity, dark corners never blue-explode.
    color_entries = {}
    for stock_id in ["fuji_classic_neg", "kodak_portra_800"]:
        entries = cube_lut_entries(stock_id, size=size)
        color_entries[stock_id] = entries
        assert entries.shape == (35937, 3)
        assert np.all(np.isfinite(entries)) and np.all(entries >= 0.0) and np.all(entries <= 1.0)
        assert float(np.abs(entries - identity).max()) > 0.1
        for r, g, b in [(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 1)]:
            index = r + size * g + size * size * b
            row = entries[index]
            assert float(row.max()) < 0.08, f"{stock_id} dark corner lifted: {row}"
            assert float(row.max() - row.min()) < 0.05, f"{stock_id} dark corner chroma: {row}"
    assert float(np.abs(color_entries["fuji_classic_neg"] - color_entries["kodak_portra_800"]).max()) > 0.05

    # Display P3 target: valid header and distinct encoded output vs Rec.709.
    p3 = cube_lut_entries("fuji_classic_neg", size=size, target="displayP3")
    assert float(np.abs(p3 - color_entries["fuji_classic_neg"]).max()) > 1e-3
    p3_text = serialize_cube_lut(p3, "fuji_classic_neg", "displayP3", size)
    assert p3_text.splitlines()[1].endswith("| Process: C-41 | Space: Display P3")

    # Active timing overrides (warmth / contrast / exposure) alter the baked lattice.
    base9 = cube_lut_entries("fuji_classic_neg", size=9)
    warm9 = cube_lut_entries("fuji_classic_neg", size=9, filter_warmth=0.2)
    contrast9 = cube_lut_entries("fuji_classic_neg", size=9, print_contrast=1.4)
    ev9 = cube_lut_entries("fuji_classic_neg", size=9, ev_offset=0.5)
    assert float(np.abs(warm9 - base9).max()) > 0.005
    assert float(np.abs(contrast9 - base9).max()) > 0.005
    assert float(np.abs(ev9 - base9).max()) > 0.005

