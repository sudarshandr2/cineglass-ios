#!/usr/bin/env python3
"""CineGlass Stage 9B - generate the 19 calibrated film stock JSONs (catalog of 23).

The four original Stage 3 stocks (`vision3_500t_2383`, `vision3_250d_2383`,
`vision3_500t_3513`, `archival_faded_print`) are never touched. This script derives the 19
Stage 9B additions from the same calibrated V2 schema so they stay 100% compatible with the
golden-parity FilmPipeline, and adds the optional Stage 9B metadata fields
(shortCode / brand / processType / category / isoRating / colorBalanceKelvin / tagline / tags /
canisterPalette / orangeMask / monochrome / structuralMTFSigma).
"""
from __future__ import annotations

import copy
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
STOCK_DIR = ROOT / "Resources" / "FilmStocks"
CATALOG_DIR = STOCK_DIR / "catalog"

BASE_COLOR = json.loads((STOCK_DIR / "vision3_500t_2383.json").read_text(encoding="utf-8"))
PRINT_3513 = json.loads((STOCK_DIR / "vision3_500t_3513.json").read_text(encoding="utf-8"))["printStock"]

IDENTITY = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]]

# ---------------------------------------------------------------------------
# Calibrated stock table
# ---------------------------------------------------------------------------
# Each entry overrides the base V2 schema. `print` selects the calibrated print stock curve.
STOCKS = [
    # --- Kodak Color Negative (6) ---
    dict(
        id="kodak_portra_160", brand="Kodak", displayName="Kodak Portra 160", shortBadge="Portra 160",
        shortCode="Portra 160", processType="colorNegative", category="colorNegative",
        isoRating=160, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="Low-speed portrait negative: fine grain, creamy skin tones, gentle halation on Kodak 2383.",
        tagline="Fine-grain portrait negative with creamy skin tones.",
        tags=["portrait", "skin-tone", "fine-grain", "daylight", "kodak", "negative"],
        palette=["#D9A441", "#232326", "#F2C879"], structuralMTFSigma=0.45, orangeMask="kodak",
        gamma=[0.58, 0.59, 0.60], dMin=[0.15, 0.15, 0.19], dMax=[2.44, 2.50, 2.56],
        layerSpeed=[-0.008, 0.0, 0.012], halation=(0.94, 0.10, 0.007, [1.0, 0.36, 0.10]),
        grain=(0.0048, 0.0049, 0.0054, 0.70), dirEdge=0.11, sat=0.97, printContrast=1.0,
        highlightDesat=(0.54, 0.38), cat16=0.72, dye=[[1.01, 0.0, -0.005], [0.0, 1.0, 0.0], [-0.004, 0.0, 0.995]],
    ),
    dict(
        id="kodak_portra_400", brand="Kodak", displayName="Kodak Portra 400", shortBadge="Portra 400",
        shortCode="Portra 400", processType="colorNegative", category="colorNegative",
        isoRating=400, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="The everyday portrait negative: wide latitude, soft warm shadows, flexible highlights on 2383.",
        tagline="Wide-latitude portrait negative with soft warm shadows.",
        tags=["portrait", "wedding", "latitude", "daylight", "kodak", "negative", "skin-tone"],
        palette=["#D08A3E", "#232326", "#F5D08A"], structuralMTFSigma=0.64, orangeMask="kodak",
        gamma=[0.60, 0.60, 0.60], dMin=[0.16, 0.15, 0.20], dMax=[2.52, 2.56, 2.60],
        layerSpeed=[-0.010, 0.0, 0.012], halation=(0.93, 0.14, 0.008, [1.0, 0.34, 0.09]),
        grain=(0.0068, 0.0071, 0.0076, 0.80), dirEdge=0.12, sat=0.99, printContrast=1.0,
        highlightDesat=(0.52, 0.40), cat16=0.72, dye=[[1.005, 0.0, -0.004], [0.0, 1.0, 0.0], [-0.003, 0.0, 0.998]],
    ),
    dict(
        id="kodak_portra_800", brand="Kodak", displayName="Kodak Portra 800", shortBadge="Portra 800",
        shortCode="Portra 800", processType="colorNegative", category="colorNegative",
        isoRating=800, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="High-speed portrait negative: visible organic grain, long latitude and soft halation on 2383.",
        tagline="High-speed grain and soft halation for low light.",
        tags=["portrait", "low-light", "event", "high-speed", "kodak", "negative"],
        palette=["#C97F3A", "#232326", "#F0C27D"], structuralMTFSigma=0.88, orangeMask="kodak",
        gamma=[0.60, 0.60, 0.61], dMin=[0.18, 0.16, 0.22], dMax=[2.54, 2.58, 2.62],
        layerSpeed=[-0.012, 0.0, 0.014], halation=(0.90, 0.16, 0.009, [1.0, 0.33, 0.08]),
        grain=(0.0100, 0.0104, 0.0112, 0.95), dirEdge=0.12, sat=0.96, printContrast=1.0,
        highlightDesat=(0.50, 0.42), cat16=0.70, dye=[[0.998, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.004]],
    ),
    dict(
        id="kodak_gold_200", brand="Kodak", displayName="Kodak Gold 200", shortBadge="Gold 200",
        shortCode="Gold 200", processType="colorNegative", category="colorNegative",
        isoRating=200, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="Sunny consumer negative: golden highlights, saturated blues, nostalgic warm print on 2383.",
        tagline="Golden-hour consumer negative with nostalgic warmth.",
        tags=["warm", "sunny", "consumer", "nostalgic", "daylight", "kodak", "negative"],
        palette=["#E0B23C", "#2B2620", "#FFE08A"], structuralMTFSigma=0.58, orangeMask="kodak",
        gamma=[0.60, 0.60, 0.60], dMin=[0.15, 0.15, 0.18], dMax=[2.50, 2.54, 2.58],
        layerSpeed=[-0.014, 0.0, 0.016], halation=(0.93, 0.13, 0.008, [1.0, 0.38, 0.10]),
        grain=(0.0060, 0.0062, 0.0068, 0.78), dirEdge=0.12, sat=1.05, printContrast=1.0,
        highlightDesat=(0.50, 0.44), cat16=0.72, dye=[[1.03, 0.0, -0.01], [0.005, 1.0, -0.005], [-0.01, 0.0, 0.98]],
    ),
    dict(
        id="kodak_ultramax_400", brand="Kodak", displayName="Kodak UltraMax 400", shortBadge="UltraMax 400",
        shortCode="UltraMax 400", processType="colorNegative", category="colorNegative",
        isoRating=400, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="Vivid all-round 400 negative: punchy blues, warm saturated reds and expressive grain on 2383.",
        tagline="Punchy saturated 400 negative for action and blue skies.",
        tags=["vivid", "blue-sky", "action", "daylight", "kodak", "negative", "high-speed"],
        palette=["#E36F2E", "#22252B", "#FFD24A"], structuralMTFSigma=0.74, orangeMask="kodak",
        gamma=[0.60, 0.60, 0.61], dMin=[0.16, 0.15, 0.19], dMax=[2.54, 2.58, 2.62],
        layerSpeed=[-0.012, 0.0, 0.015], halation=(0.90, 0.18, 0.009, [1.0, 0.32, 0.08]),
        grain=(0.0075, 0.0078, 0.0084, 0.85), dirEdge=0.13, sat=1.09, printContrast=1.02,
        highlightDesat=(0.48, 0.42), cat16=0.72, dye=[[1.025, 0.0, -0.008], [0.0, 1.005, -0.004], [-0.012, 0.0, 0.985]],
    ),
    dict(
        id="kodak_ektar_100", brand="Kodak", displayName="Kodak Ektar 100", shortBadge="Ektar 100",
        shortCode="Ektar 100", processType="colorNegative", category="colorNegative",
        isoRating=100, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="World's finest grain colour negative: crisp micro-contrast, vivid reds and cool shadows on 2383.",
        tagline="Ultra-fine grain with vivid colour and crisp micro-contrast.",
        tags=["fine-grain", "vivid", "landscape", "studio", "daylight", "kodak", "negative"],
        palette=["#D6382E", "#1C2230", "#F2F2F4"], structuralMTFSigma=0.40, orangeMask="kodak",
        gamma=[0.63, 0.63, 0.64], dMin=[0.13, 0.13, 0.17], dMax=[2.58, 2.62, 2.66],
        layerSpeed=[-0.008, 0.0, 0.010], halation=(0.95, 0.08, 0.007, [1.0, 0.36, 0.10]),
        grain=(0.0038, 0.0039, 0.0043, 0.62), dirEdge=0.14, sat=1.08, printContrast=1.03,
        highlightDesat=(0.55, 0.36), cat16=0.74, dye=[[1.02, 0.0, -0.006], [0.0, 1.01, -0.004], [-0.008, 0.0, 0.99]],
    ),
    # --- Kodak Cinema & CineStill (3 new) ---
    dict(
        id="kodak_vision3_50d_2383", brand="Kodak", displayName="Vision3 50D · Kodak 2383", shortBadge="50D · 2383",
        shortCode="50D", processType="colorNegative", category="cinemaNegative",
        isoRating=50, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="Daylight motion-picture negative (ISO 50, gamma 0.60): ultra-fine grain, restrained halation, printed on Kodak 2383.",
        tagline="Ultra-fine daylight cinema negative printed on 2383.",
        tags=["cinema", "daylight", "fine-grain", "motion-picture", "kodak", "negative", "vision3"],
        palette=["#3C7A4A", "#141414", "#E8D9A8"], structuralMTFSigma=0.40, orangeMask="kodak",
        gamma=[0.60, 0.60, 0.60], dMin=[0.15, 0.14, 0.18], dMax=[2.48, 2.52, 2.56],
        layerSpeed=[-0.008, 0.0, 0.010], halation=(0.95, 0.07, 0.007, [1.0, 0.38, 0.11]),
        grain=(0.0040, 0.0041, 0.0046, 0.65), dirEdge=0.12, sat=1.0, printContrast=1.0,
        highlightDesat=(0.54, 0.38), cat16=0.74, dye=IDENTITY,
    ),
    dict(
        id="cinestill_400d", brand="CineStill", displayName="CineStill 400D", shortBadge="400D",
        shortCode="400D", processType="colorNegative", category="cinemaNegative",
        isoRating=400, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="Remjet-removed daylight cinema negative: glowing red halation, fine grain, flexible latitude on 2383.",
        tagline="Daylight cinema emulsion with glowing red halation.",
        tags=["cinema", "halation", "daylight", "remjet", "motion-picture", "cinestill", "negative", "vivid"],
        palette=["#C0392B", "#1B1B1D", "#F4B183"], structuralMTFSigma=0.66, orangeMask="cinestill",
        gamma=[0.60, 0.60, 0.61], dMin=[0.15, 0.14, 0.18], dMax=[2.52, 2.56, 2.60],
        layerSpeed=[-0.010, 0.0, 0.012], halation=(0.86, 0.52, 0.012, [1.0, 0.30, 0.07]),
        grain=(0.0070, 0.0072, 0.0078, 0.82), dirEdge=0.12, sat=1.02, printContrast=1.0,
        highlightDesat=(0.50, 0.42), cat16=0.72, dye=[[1.01, 0.0, -0.005], [0.0, 1.0, 0.0], [-0.004, 0.0, 0.997]],
    ),
    dict(
        id="cinestill_800t", brand="CineStill", displayName="CineStill 800T", shortBadge="800T",
        shortCode="800T", processType="colorNegative", category="cinemaNegative",
        isoRating=800, balanceKelvin=3200, colorBalanceKelvin=3400, print="2383",
        description="Remjet-removed tungsten cinema negative: unmistakable red-orange halation around bright practicals, cyan shadows, on 2383.",
        tagline="Tungsten cinema emulsion famous for red-orange halation at night.",
        tags=["cinema", "tungsten", "halation", "night", "neon", "remjet", "motion-picture", "cinestill", "negative"],
        palette=["#D9482B", "#17181C", "#FF9E6E"], structuralMTFSigma=0.90, orangeMask="cinestill",
        gamma=[0.60, 0.60, 0.61], dMin=[0.17, 0.15, 0.21], dMax=[2.54, 2.58, 2.62],
        layerSpeed=[-0.016, 0.0, 0.014], halation=(0.80, 0.72, 0.014, [1.0, 0.24, 0.05]),
        grain=(0.0100, 0.0104, 0.0112, 0.96), dirEdge=0.13, sat=1.03, printContrast=1.0,
        highlightDesat=(0.48, 0.44), cat16=0.66, dye=[[0.985, 0.0, 0.006], [0.0, 0.995, 0.0], [0.008, 0.0, 1.015]],
    ),
    # --- Fujifilm Color & Slide (7 new) ---
    dict(
        id="fuji_classic_chrome", brand="Fujifilm", displayName="Fuji Classic Chrome", shortBadge="Classic Chrome",
        shortCode="Classic Chrome", processType="colorNegative", category="colorNegative",
        isoRating=200, balanceKelvin=5500, colorBalanceKelvin=5500, print="3513",
        description="Documentary-inspired muted negative: desaturated reds, deep cyan shadows, gentle contrast on Fuji 3513.",
        tagline="Muted documentary palette with deep cyan shadows.",
        tags=["documentary", "muted", "subtle", "street", "fujifilm", "negative", "fuji"],
        palette=["#3E6E8E", "#1E2329", "#C8D3D8"], structuralMTFSigma=0.62, orangeMask="fuji",
        gamma=[0.61, 0.61, 0.61], dMin=[0.16, 0.15, 0.19], dMax=[2.50, 2.54, 2.58],
        layerSpeed=[-0.008, 0.0, 0.012], halation=(0.93, 0.10, 0.008, [1.0, 0.36, 0.10]),
        grain=(0.0060, 0.0061, 0.0066, 0.78), dirEdge=0.12, sat=0.82, printContrast=1.02,
        highlightDesat=(0.52, 0.40), cat16=0.72, dye=[[0.95, 0.0, 0.01], [-0.01, 1.0, 0.01], [0.0, 0.02, 1.02]],
    ),
    dict(
        id="fuji_classic_neg", brand="Fujifilm", displayName="Fuji Classic Neg", shortBadge="Classic Neg",
        shortCode="Classic Neg", processType="colorNegative", category="colorNegative",
        isoRating=200, balanceKelvin=5500, colorBalanceKelvin=5500, print="3513",
        description="Nostalgic 1970s negative palette: green-cyan shadows, amber highlights and tactile grain on Fuji 3513.",
        tagline="Nostalgic street palette with green-cyan shadows.",
        tags=["street", "nostalgic", "documentary", "fujifilm", "negative", "fuji"],
        palette=["#4D6B4F", "#1D2321", "#D9B36C"], structuralMTFSigma=0.74, orangeMask="fuji",
        gamma=[0.61, 0.61, 0.62], dMin=[0.17, 0.16, 0.20], dMax=[2.52, 2.56, 2.60],
        layerSpeed=[-0.012, 0.0, 0.014], halation=(0.91, 0.12, 0.008, [1.0, 0.35, 0.10]),
        grain=(0.0074, 0.0076, 0.0082, 0.86), dirEdge=0.12, sat=0.92, printContrast=1.03,
        highlightDesat=(0.50, 0.40), cat16=0.70, dye=[[0.95, 0.015, 0.0], [-0.02, 1.02, 0.0], [-0.01, 0.02, 1.01]],
    ),
    dict(
        id="fuji_provia_100f", brand="Fujifilm", displayName="Fuji Provia 100F", shortBadge="Provia 100F",
        shortCode="Provia 100F", processType="e6Slide", category="slide",
        isoRating=100, balanceKelvin=5500, colorBalanceKelvin=5500, print="3513",
        description="Balanced E-6 colour reversal slide: direct positive dye image, zero orange mask, faithful neutral colour.",
        tagline="Balanced E-6 slide with faithful colour and fine grain.",
        tags=["slide", "e6", "reversal", "landscape", "neutral", "vivid", "fujifilm", "fuji"],
        palette=["#2E5E8C", "#F5F5F7", "#7FB2E5"], structuralMTFSigma=0.44, orangeMask=None,
        gamma=[0.72, 0.72, 0.72], dMin=[0.08, 0.09, 0.10], dMax=[2.92, 3.00, 3.08],
        layerSpeed=[-0.004, 0.0, 0.006], halation=(0.96, 0.05, 0.006, [1.0, 0.40, 0.12]),
        grain=(0.0040, 0.0041, 0.0045, 0.65), dirEdge=0.10, sat=1.04, printContrast=1.0,
        highlightDesat=(0.58, 0.32), cat16=0.76, dye=IDENTITY,
    ),
    dict(
        id="fuji_velvia_50", brand="Fujifilm", displayName="Fuji Velvia 50", shortBadge="Velvia 50",
        shortCode="Velvia 50", processType="e6Slide", category="slide",
        isoRating=50, balanceKelvin=5500, colorBalanceKelvin=5500, print="3513",
        description="Legendary high-saturation E-6 slide: dense velvety blacks, electric reds and greens, ultra-fine grain, zero orange mask.",
        tagline="Hyper-saturated E-6 landscape slide with dense blacks.",
        tags=["slide", "e6", "reversal", "vivid", "landscape", "saturated", "fujifilm", "fuji"],
        palette=["#C2185B", "#101114", "#4CAF50"], structuralMTFSigma=0.38, orangeMask=None,
        gamma=[0.78, 0.78, 0.78], dMin=[0.07, 0.08, 0.09], dMax=[3.10, 3.18, 3.25],
        layerSpeed=[-0.006, 0.0, 0.008], halation=(0.97, 0.04, 0.006, [1.0, 0.40, 0.12]),
        grain=(0.0034, 0.0035, 0.0039, 0.60), dirEdge=0.10, sat=1.28, printContrast=1.04,
        highlightDesat=(0.60, 0.30), cat16=0.76, dye=IDENTITY,
    ),
    dict(
        id="fuji_astia_soft", brand="Fujifilm", displayName="Fuji Astia 100F Soft", shortBadge="Astia Soft",
        shortCode="Astia Soft", processType="e6Slide", category="slide",
        isoRating=100, balanceKelvin=5500, colorBalanceKelvin=5500, print="3513",
        description="Soft portrait E-6 reversal slide: gentle contrast, pastel skin tones, fine grain, zero orange mask.",
        tagline="Soft pastel E-6 portrait slide with gentle contrast.",
        tags=["slide", "e6", "reversal", "portrait", "soft", "pastel", "skin-tone", "fujifilm", "fuji"],
        palette=["#E8B4B8", "#F5F5F7", "#B8D4E8"], structuralMTFSigma=0.42, orangeMask=None,
        gamma=[0.70, 0.70, 0.70], dMin=[0.09, 0.10, 0.11], dMax=[2.78, 2.84, 2.90],
        layerSpeed=[-0.004, 0.0, 0.006], halation=(0.96, 0.06, 0.006, [1.0, 0.40, 0.12]),
        grain=(0.0042, 0.0043, 0.0047, 0.66), dirEdge=0.09, sat=0.94, printContrast=0.98,
        highlightDesat=(0.56, 0.34), cat16=0.76, dye=IDENTITY,
    ),
    dict(
        id="fuji_pro_400h", brand="Fujifilm", displayName="Fuji Pro 400H", shortBadge="Pro 400H",
        shortCode="Pro 400H", processType="colorNegative", category="colorNegative",
        isoRating=400, balanceKelvin=5500, colorBalanceKelvin=5500, print="3513",
        description="Airy pastel portrait negative: mint-cyan shadows, soft blush highlights and mellow grain on Fuji 3513.",
        tagline="Airy pastel portrait negative with mint-cyan shadows.",
        tags=["portrait", "wedding", "pastel", "daylight", "fujifilm", "negative", "fuji", "skin-tone"],
        palette=["#8FC1B5", "#22262A", "#F6E3D7"], structuralMTFSigma=0.70, orangeMask="fuji",
        gamma=[0.59, 0.59, 0.60], dMin=[0.16, 0.15, 0.19], dMax=[2.46, 2.52, 2.58],
        layerSpeed=[-0.010, 0.0, 0.012], halation=(0.93, 0.13, 0.008, [1.0, 0.38, 0.10]),
        grain=(0.0070, 0.0072, 0.0078, 0.82), dirEdge=0.11, sat=0.94, printContrast=0.99,
        highlightDesat=(0.54, 0.38), cat16=0.72, dye=[[0.985, 0.005, 0.0], [-0.008, 1.015, 0.0], [0.0, 0.012, 1.005]],
    ),
    dict(
        id="fuji_reala_ace", brand="Fujifilm", displayName="Fuji Reala Ace", shortBadge="Reala Ace",
        shortCode="Reala Ace", processType="colorNegative", category="colorNegative",
        isoRating=100, balanceKelvin=5500, colorBalanceKelvin=5500, print="3513",
        description="Fine-grain daylight negative: true-to-life colour, crisp cyan blues and smooth highlight roll-off on Fuji 3513.",
        tagline="True-to-life fine-grain negative with crisp cyan blues.",
        tags=["consumer", "daylight", "fine-grain", "natural", "fujifilm", "negative", "fuji"],
        palette=["#2F80A8", "#F2F2F4", "#F0C36A"], structuralMTFSigma=0.48, orangeMask="fuji",
        gamma=[0.62, 0.62, 0.62], dMin=[0.14, 0.14, 0.18], dMax=[2.56, 2.60, 2.64],
        layerSpeed=[-0.008, 0.0, 0.010], halation=(0.94, 0.09, 0.007, [1.0, 0.38, 0.10]),
        grain=(0.0042, 0.0043, 0.0047, 0.64), dirEdge=0.12, sat=1.02, printContrast=1.01,
        highlightDesat=(0.56, 0.36), cat16=0.74, dye=[[0.995, 0.0, 0.0], [0.0, 1.005, 0.0], [-0.008, 0.0, 1.008]],
    ),
    # --- Black & White (3) ---
    dict(
        id="kodak_trix_400", brand="Kodak", displayName="Kodak Tri-X 400", shortBadge="Tri-X 400",
        shortCode="Tri-X 400", processType="blackAndWhite", category="blackAndWhite",
        isoRating=400, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="Iconic panchromatic B&W negative: punchy contrast, forgiving exposure, unmistakable clumpy grain and silver paper tone.",
        tagline="Iconic gritty panchromatic B&W with clumpy grain.",
        tags=["black-and-white", "bw", "street", "documentary", "grain", "push", "kodak", "negative"],
        palette=["#1C1C1E", "#F5F5F7", "#8E8E93"], structuralMTFSigma=1.25, orangeMask=None,
        monochrome=True, gamma=[0.62, 0.62, 0.62], dMin=[0.12, 0.12, 0.12], dMax=[2.62, 2.62, 2.62],
        layerSpeed=[0.0, 0.0, 0.0], halation=(0.95, 0.05, 0.006, [1.0, 1.0, 1.0]),
        grain=(0.0130, 0.0130, 0.0130, 1.25), dirEdge=0.08, sat=0.0, printContrast=1.06,
        highlightDesat=(0.50, 0.45), cat16=0.72, dye=IDENTITY,
    ),
    dict(
        id="fuji_acros_100", brand="Fujifilm", displayName="Fuji Acros 100 II", shortBadge="Acros 100",
        shortCode="Acros 100", processType="blackAndWhite", category="blackAndWhite",
        isoRating=100, balanceKelvin=5500, colorBalanceKelvin=5500, print="3513",
        description="Orthopanchromatic fine-grain B&W: silky tonality, deep blacks, smooth highlight roll-off and minimal grain.",
        tagline="Silky orthopanchromatic B&W with fine grain and deep blacks.",
        tags=["black-and-white", "bw", "landscape", "fine-grain", "orthopanchromatic", "fujifilm", "negative"],
        palette=["#222426", "#F5F5F7", "#A7ABB0"], structuralMTFSigma=0.46, orangeMask=None,
        monochrome=True, gamma=[0.64, 0.64, 0.64], dMin=[0.10, 0.10, 0.10], dMax=[2.72, 2.72, 2.72],
        layerSpeed=[0.0, 0.0, 0.0], halation=(0.96, 0.04, 0.006, [1.0, 1.0, 1.0]),
        grain=(0.0058, 0.0058, 0.0058, 0.65), dirEdge=0.08, sat=0.0, printContrast=1.0,
        highlightDesat=(0.55, 0.40), cat16=0.74, dye=IDENTITY,
    ),
    dict(
        id="ilford_hp5_400", brand="Ilford", displayName="Ilford HP5 Plus 400", shortBadge="HP5 400",
        shortCode="HP5 Plus", processType="blackAndWhite", category="blackAndWhite",
        isoRating=400, balanceKelvin=5500, colorBalanceKelvin=5500, print="2383",
        description="Versatile British panchromatic B&W: broad midtones, reportage grit, high-contrast push look and classic grain.",
        tagline="Versatile reportage B&W with broad midtones and grit.",
        tags=["black-and-white", "bw", "reportage", "high-contrast", "grain", "street", "ilford", "negative"],
        palette=["#2A2A2C", "#F5F5F7", "#B0B0B4"], structuralMTFSigma=1.12, orangeMask=None,
        monochrome=True, gamma=[0.61, 0.61, 0.61], dMin=[0.13, 0.13, 0.13], dMax=[2.58, 2.58, 2.58],
        layerSpeed=[0.0, 0.0, 0.0], halation=(0.95, 0.05, 0.006, [1.0, 1.0, 1.0]),
        grain=(0.0118, 0.0118, 0.0118, 1.15), dirEdge=0.08, sat=0.0, printContrast=1.04,
        highlightDesat=(0.50, 0.44), cat16=0.72, dye=IDENTITY,
    ),
]

ORANGE_MASKS = {
    "kodak": {"dMask0RGB": [0.20, 0.46, 0.78], "kappa": 0.55, "dBaseRGB": [0.05, 0.08, 0.14]},
    "fuji": {"dMask0RGB": [0.17, 0.42, 0.72], "kappa": 0.48, "dBaseRGB": [0.04, 0.07, 0.12]},
    "cinestill": {"dMask0RGB": [0.18, 0.43, 0.74], "kappa": 0.52, "dBaseRGB": [0.035, 0.06, 0.11]},
}


def build_stock(entry: dict) -> dict:
    s = copy.deepcopy(BASE_COLOR)
    s["id"] = entry["id"]
    s["displayName"] = entry["displayName"]
    s["shortBadge"] = entry["shortBadge"]
    s["description"] = entry["description"]
    s["balanceKelvin"] = float(entry["balanceKelvin"])
    s["cat16DegreeFactor"] = float(entry["cat16"])

    hal_t, hal_s, hal_r, hal_tint = entry["halation"]
    s["halation"] = {
        "threshold": hal_t, "strength": hal_s, "radiusFraction": hal_r, "tintRGB": hal_tint,
    }
    s["negativeCurve"] = {
        "formula": "logistic",
        "gammaRGB": entry["gamma"],
        "dMinRGB": entry["dMin"],
        "dMaxRGB": entry["dMax"],
        "layerSpeedLogE": entry["layerSpeed"],
    }
    base_dir = s["dirCoupler"]["interlayerMatrix3x3"]
    s["dirCoupler"] = {
        "edgeStrength": entry["dirEdge"],
        "edgeSigmaPx": 1.0,
        "interlayerMatrix3x3": base_dir,
        "densityModulation": 0.50,
    }
    g_r, g_g, g_b, clump = entry["grain"]
    s["grain"] = {"sigmaRGB": [g_r, g_g, g_b], "clumpSigmaPx": clump, "dMin": 0.02}
    s["negativeFade"] = {
        "enabled": False,
        "baseFogLiftRGB": [0.075, 0.055, 0.095],
        "shoulderSoften": 0.42,
        "shoulderKnee": 1.42,
    }
    if entry["print"] == "3513":
        s["printStock"] = copy.deepcopy(PRINT_3513)
        s["printStock"]["defaultPrinterLightsRGB"] = [25, 25, 25]
    # else keep the base 2383 printStock block
    s["printFade"] = {
        "enabled": False,
        "dyeAttenuationCMY": [0.40, 0.22, 0.15],
        "densityLiftRGB": [0.030, 0.015, 0.040],
    }
    hd_start, hd_strength = entry["highlightDesat"]
    s["export"] = {
        "dyeMatrix3x3": entry["dye"],
        "highlightDesatStart": hd_start,
        "highlightDesatStrength": hd_strength,
        "saturation": entry["sat"],
    }
    s["timing"] = copy.deepcopy(BASE_COLOR["timing"])
    s["timing"]["printContrast"] = entry["printContrast"]
    s["timing"]["printSaturation"] = 1.0

    # Stage 9B optional metadata
    s["shortCode"] = entry["shortCode"]
    s["brand"] = entry["brand"]
    s["processType"] = entry["processType"]
    s["category"] = entry["category"]
    s["isoRating"] = float(entry["isoRating"])
    s["colorBalanceKelvin"] = float(entry["colorBalanceKelvin"])
    s["tagline"] = entry["tagline"]
    s["tags"] = entry["tags"]
    s["canisterPalette"] = entry["palette"]
    s["structuralMTFSigma"] = float(entry["structuralMTFSigma"])
    if entry.get("monochrome"):
        s["monochrome"] = True
    if entry.get("orangeMask") in ORANGE_MASKS:
        s["orangeMask"] = ORANGE_MASKS[entry["orangeMask"]]
    return s


def main() -> int:
    written = 0
    for entry in STOCKS:
        stock = build_stock(entry)
        CATALOG_DIR.mkdir(parents=True, exist_ok=True)
        path = CATALOG_DIR / f"{entry['id']}.json"
        path.write_text(json.dumps(stock, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        written += 1
        print(f"wrote {path.name}  ({stock['displayName']} · {entry['processType']} · ISO {entry['isoRating']})")
    print(f"\n{written} Stage 9B film stocks written; catalog total = {written + 4}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
