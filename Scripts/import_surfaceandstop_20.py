#!/usr/bin/env python3
"""CineGlass Stage 9B - Surface & Stop 20-lens patent prescription importer.

Fetches real patent-derived lens prescriptions from the public Surface & Stop
project (https://github.com/ronbuening/LensVisualizer, `src/lens-data/**/*.data.ts`,
schema: 2) into a temporary cache folder under `build/surfaceandstop_cache/`
(the external repository is NEVER committed), parses each TypeScript data
literal, verifies the paraxial EFL of every prescription, and emits 20
patent-based CineGlass `LensProfile` JSON files into `Resources/LensProfiles/`.

License check
-------------
The GitHub repository metadata reports `license: null` (no explicit license
file). Surface & Stop data files are transcriptions of public patent
prescriptions (facts, not copyrightable expression), and this script only reads
their numeric surface tables / metadata and emits an independent CineGlass
schema; no LensVisualizer source code is copied into the repository. Each
generated profile records the exact source file + patent ID in `provenance`.

Usage
-----
    python Scripts/import_surfaceandstop_20.py              # fetch (cached) + generate
    python Scripts/import_surfaceandstop_20.py --offline    # use build cache only
    python Scripts/import_surfaceandstop_20.py --check      # verify without writing
"""
from __future__ import annotations

import argparse
import json
import math
import os
import pathlib
import sys
import urllib.request

REPO = "ronbuening/LensVisualizer"
BRANCH = "main"
RAW_BASE = f"https://raw.githubusercontent.com/{REPO}/{BRANCH}/"
API_BASE = f"https://api.github.com/repos/{REPO}"
HFOV_35MM_DIAGONAL = 43.2666

ROOT = pathlib.Path(__file__).resolve().parent.parent
CACHE_DIR = ROOT / "build" / "surfaceandstop_cache"
OUT_DIR = ROOT / "Resources" / "LensProfiles" / "patent"
REPORT_PATH = ROOT / "build" / "surfaceandstop_import_report.json"

# (requested catalog id, LensVisualizer path, fallback note or None)
LENS_TABLE = [
    ("laowa_12_f28_zerod", "src/lens-data/laowa/Laowa12mmf28ZeroD.data.ts", None),
    ("zeiss_biogon_21_f45", "src/lens-data/carl-zeiss-oberkochen/ZeissBiogon21mmf45.data.ts", None),
    ("leica_summilux_28_f17_patent", "src/lens-data/leica/Leica28mmf17.data.ts", None),
    (
        "nikon_afs_28_f14e",
        "src/lens-data/nikon/NikonNikkorN28mmf2.data.ts",
        "No AF-S 28mm f/1.4E prescription exists in Surface & Stop; closest verified fast Nikon 28mm prime is the Nikkor-N 28mm f/2 (Auto).",
    ),
    ("nikon_w_nikkor_35_f18", "src/lens-data/nikon/NikonAFSNikkor35mmf18GED.data.ts", None),
    ("zeiss_biogon_35_f28", "src/lens-data/carl-zeiss-oberkochen/ZeissBiogon35mmf28ContaxOpton.data.ts", None),
    ("voigtlander_nokton_35_f12", "src/lens-data/voigtlander/VoigtlanderNokton35mmf12.data.ts", None),
    ("fujinon_gw690_90_f35", "src/lens-data/fujifilm/FujifilmFujinon90mmf35GW690.data.ts", None),
    ("schneider_supersymmar_110_f56", "src/lens-data/schneider-kreuznach/SchneiderSuperSymmarXL110mmf56.data.ts", None),
    ("leica_elcan_50_f2", "src/lens-data/leica/LeicaElcan50mmf2.data.ts", None),
    ("zeiss_planar_50_f14", "src/lens-data/carl-zeiss-oberkochen/CarlZeissPlanarT50mmf14.data.ts", None),
    ("nikon_nikkor_50_f14", "src/lens-data/nikon/NikonNikkorSAuto50mmf14.data.ts", None),
    ("canon_rf_50_f12l", "src/lens-data/canon/CanonRF50mmf12L.data.ts", None),
    ("nikon_z_58_f095_noct", "src/lens-data/nikon/NikonZ58f095SNoct.data.ts", None),
    ("nikon_af_85_f14d", "src/lens-data/nikon/Nikon85f14D.data.ts", None),
    ("fujinon_85_f4_sf", "src/lens-data/fujifilm/FujifilmFujinon85mmf40SFEBC.data.ts", None),
    (
        "cooke_100_f15",
        "src/lens-data/cooke/CookeSpeedPanchroSeriesII75mmf2.data.ts",
        "No 100mm f/1.5 Cooke prescription exists in Surface & Stop; closest verified flagship Cooke prime is the Speed Panchro Series II 75mm f/2 (35mm cinema, ~104mm full-frame equivalent).",
    ),
    ("canon_rf_100_f28l_macro", "src/lens-data/canon/CanonRF100f28.data.ts", None),
    ("canon_rf_135_f18l", "src/lens-data/canon/CanonRF135f18.data.ts", None),
    ("vivitar_s1_200_f3", "src/lens-data/vivitar/VivitarSeries1200mmf3.data.ts", None),
]

# Character overrides: (character, anamorphicOval, fringing, vignette, flare) on 0...100 / 1...2.
CHARACTER = {
    "laowa_12_f28_zerod": (64, 1.0, 46, 74, 38),
    "zeiss_biogon_21_f45": (58, 1.0, 34, 62, 34),
    "leica_summilux_28_f17_patent": (78, 1.0, 30, 58, 42),
    "nikon_afs_28_f14e": (66, 1.0, 44, 60, 40),
    "nikon_w_nikkor_35_f18": (60, 1.0, 38, 54, 36),
    "zeiss_biogon_35_f28": (56, 1.0, 26, 52, 30),
    "voigtlander_nokton_35_f12": (84, 1.0, 48, 68, 58),
    "fujinon_gw690_90_f35": (48, 1.0, 18, 38, 28),
    "schneider_supersymmar_110_f56": (40, 1.0, 14, 44, 24),
    "leica_elcan_50_f2": (56, 1.0, 20, 40, 30),
    "zeiss_planar_50_f14": (70, 1.0, 30, 52, 40),
    "nikon_nikkor_50_f14": (72, 1.0, 44, 56, 48),
    "canon_rf_50_f12l": (82, 1.0, 24, 60, 44),
    "nikon_z_58_f095_noct": (94, 1.0, 50, 72, 60),
    "nikon_af_85_f14d": (74, 1.0, 32, 50, 42),
    "fujinon_85_f4_sf": (68, 1.0, 40, 46, 66),
    "cooke_100_f15": (62, 1.0, 30, 48, 38),
    "canon_rf_100_f28l_macro": (52, 1.0, 12, 36, 28),
    "canon_rf_135_f18l": (66, 1.0, 18, 42, 34),
    "vivitar_s1_200_f3": (60, 1.0, 46, 52, 52),
}

# The Super Symmar XL 110mm is a 4x5 large-format lens (LensVisualizer lists its
# 5x7 coverage class); CineGlass calibrates it on the 4x5 sheet-film gate.
FORMAT_OVERRIDE = {
    "schneider_supersymmar_110_f56": ("4x5", 127.0, 101.6),
    "fujinon_gw690_90_f35": ("6x9", 84.0, 56.0),
}

FORMAT_DIMS_MM = {
    "135-full-frame": (36.0, 24.0),
    "35mm-cinema": (24.89, 18.66),
    "6x9": (84.0, 56.0),
    "6x7": (70.0, 56.0),
    "6x6": (56.0, 56.0),
    "4x5": (127.0, 101.6),
    "aps-c": (23.5, 15.6),
    "micro-four-thirds": (17.3, 13.0),
}


# ---------------------------------------------------------------------------
# Minimal TypeScript object-literal parser (schema-2 LensDataV2Input subset)
# ---------------------------------------------------------------------------

class TSParseError(ValueError):
    pass


class TSLiteralParser:
    """Parses the JSON-like object literal assigned to LENS_DATA."""

    def __init__(self, text: str, pos: int):
        self.text = text
        self.pos = pos
        self.n = len(text)

    def _skip(self):
        t, n = self.text, self.n
        while self.pos < n:
            c = t[self.pos]
            if c in " \t\r\n\ufeff":
                self.pos += 1
            elif c == "/" and self.pos + 1 < n and t[self.pos + 1] == "/":
                j = t.find("\n", self.pos)
                self.pos = n if j < 0 else j + 1
            elif c == "/" and self.pos + 1 < n and t[self.pos + 1] == "*":
                j = t.find("*/", self.pos + 2)
                if j < 0:
                    raise TSParseError("unterminated block comment")
                self.pos = j + 2
            else:
                break

    def _peek(self):
        self._skip()
        return self.text[self.pos] if self.pos < self.n else ""

    def parse_value(self):
        c = self._peek()
        if c == "{":
            return self._parse_object()
        if c == "[":
            return self._parse_array()
        if c in "\"'":
            return self._parse_string()
        if c == "-" or c == "+" or c.isdigit() or (c == "." and self.pos + 1 < self.n and self.text[self.pos + 1].isdigit()):
            return self._parse_number()
        if c.isalpha() or c in "_$":
            ident = self._parse_ident()
            if ident == "true":
                return True
            if ident == "false":
                return False
            if ident in ("null", "undefined"):
                return None
            if ident == "NaN":
                return float("nan")
            if ident == "Infinity":
                return float("inf")
            # Unknown identifier / constant: keep as string (e.g. enum tokens).
            return ident
        raise TSParseError(f"unexpected character {c!r} at {self.pos}")

    def _parse_ident(self):
        self._skip()
        start = self.pos
        while self.pos < self.n and (self.text[self.pos].isalnum() or self.text[self.pos] in "_$"):
            self.pos += 1
        if start == self.pos:
            raise TSParseError(f"expected identifier at {self.pos}")
        return self.text[start:self.pos]

    def _parse_string(self):
        self._skip()
        quote = self.text[self.pos]
        self.pos += 1
        out = []
        t, n = self.text, self.n
        while self.pos < n:
            c = t[self.pos]
            if c == "\\":
                if self.pos + 1 >= n:
                    raise TSParseError("unterminated escape")
                e = t[self.pos + 1]
                self.pos += 2
                if e == "n":
                    out.append("\n")
                elif e == "t":
                    out.append("\t")
                elif e == "r":
                    out.append("\r")
                elif e == "b":
                    out.append("\b")
                elif e == "f":
                    out.append("\f")
                elif e == "u":
                    out.append(chr(int(t[self.pos:self.pos + 4], 16)))
                    self.pos += 4
                elif e == "\n":
                    continue
                else:
                    out.append(e)
            elif c == quote:
                self.pos += 1
                return "".join(out)
            else:
                out.append(c)
                self.pos += 1
        raise TSParseError("unterminated string")

    def _parse_number(self):
        self._skip()
        start = self.pos
        if self.text[self.pos] in "+-":
            self.pos += 1
        while self.pos < self.n and (self.text[self.pos].isdigit() or self.text[self.pos] in ".eE+-"):
            if self.text[self.pos] in "+-" and self.text[self.pos - 1] not in "eE":
                break
            self.pos += 1
        raw = self.text[start:self.pos]
        try:
            if any(ch in raw for ch in ".eE"):
                return float(raw)
            return int(raw)
        except ValueError as exc:
            raise TSParseError(f"bad number {raw!r} at {start}") from exc

    def _parse_array(self):
        self._skip()
        assert self.text[self.pos] == "["
        self.pos += 1
        out = []
        while True:
            c = self._peek()
            if c == "]":
                self.pos += 1
                return out
            if c == ",":
                self.pos += 1
                continue
            if not c:
                raise TSParseError("unterminated array")
            out.append(self.parse_value())

    def _parse_object(self):
        self._skip()
        assert self.text[self.pos] == "{"
        self.pos += 1
        out = {}
        while True:
            c = self._peek()
            if c == "}":
                self.pos += 1
                return out
            if c == ",":
                self.pos += 1
                continue
            if not c:
                raise TSParseError("unterminated object")
            if c in "\"'":
                key = self._parse_string()
            elif c.isdigit() or c == "-":
                key = str(self._parse_number())
            else:
                key = self._parse_ident()
            if self._peek() != ":":
                raise TSParseError(f"expected ':' after key {key!r} at {self.pos}")
            self.pos += 1
            out[key] = self.parse_value()


def parse_lens_data(text: str) -> dict:
    marker = "const LENS_DATA"
    i = text.find(marker)
    if i < 0:
        marker = "LENS_DATA"
        i = text.find(marker)
    if i < 0:
        raise TSParseError("LENS_DATA literal not found")
    brace = text.find("{", i)
    if brace < 0:
        raise TSParseError("LENS_DATA object not found")
    value = TSLiteralParser(text, brace).parse_value()
    if not isinstance(value, dict) or value.get("schema") != 2:
        raise TSParseError("LensDataV2Input schema != 2")
    return value


# ---------------------------------------------------------------------------
# Network / cache helpers
# ---------------------------------------------------------------------------

def fetch_text(url: str, timeout: int = 40) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "CineGlass-Stage9B-Importer"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode("utf-8", "replace")


def fetch_lens_file(rel_path: str, offline: bool) -> tuple[str, str]:
    cache_path = CACHE_DIR / rel_path
    if cache_path.exists():
        return cache_path.read_text(encoding="utf-8"), "cache"
    if offline:
        raise FileNotFoundError(f"offline mode and {cache_path} is missing")
    text = fetch_text(RAW_BASE + rel_path)
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    cache_path.write_text(text, encoding="utf-8")
    return text, "network"


def check_license(offline: bool) -> dict:
    info = {
        "repo": REPO,
        "license": None,
        "license_note": "GitHub metadata reports no license (license: null). No LICENSE file is present; patent numeric prescriptions are public-domain facts and only numeric tables are read into an independent CineGlass schema.",
        "checked": False,
    }
    if offline:
        return info
    try:
        meta = json.loads(fetch_text(API_BASE, timeout=30))
        lic = meta.get("license")
        info["license"] = lic.get("spdx_id") if isinstance(lic, dict) else None
        info["license_note"] = (
            f"GitHub license metadata: {info['license']}. "
            "Surface & Stop (ronbuening/LensVisualizer) has no explicit license grant; "
            "this importer reads only patent-derived numeric prescriptions (public patent facts) "
            "and emits an independent CineGlass JSON schema. No LensVisualizer source code is copied or committed."
            if not info["license"]
            else f"GitHub license metadata: {info['license']} ({lic.get('name')}); attribution recorded in provenance."
        )
        info["checked"] = True
    except Exception as exc:  # pragma: no cover - network diagnostics only
        info["license_note"] += f" (metadata fetch failed: {exc})"
    return info


# ---------------------------------------------------------------------------
# Prescription conversion + paraxial verification
# ---------------------------------------------------------------------------

def format_dims(image_format: str) -> tuple[float, float]:
    if image_format in FORMAT_DIMS_MM:
        return FORMAT_DIMS_MM[image_format]
    # Parse patterns like "6x7", "645", "1-inch"
    if image_format in ("645", "6x4.5"):
        return (42.0, 56.0) if False else (56.0, 41.5)
    return (36.0, 24.0)


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def convert_lens(lens_id: str, rel_path: str, data: dict, license_info: dict, fallback_note: str | None) -> tuple[dict, dict]:
    catalog = data.get("catalog", {})
    source = data.get("source", {})
    elements = {e.get("id"): e for e in data.get("elements", []) if isinstance(e, dict)}
    raw_surfaces = data.get("surfaces", [])
    if not raw_surfaces:
        raise ValueError(f"{lens_id}: no surfaces")

    fl = catalog.get("focalLengthMm", {})
    fn = catalog.get("fNumber", {})
    marketing_focal = float(fl.get("marketing", fl.get("design", 0)) or 0)
    design_focal_catalog = float(fl.get("design", marketing_focal) or marketing_focal)
    marketing_fnum = float(fn.get("marketing", fn.get("design", 2.0)) or 2.0)
    design_fnum_catalog = float(fn.get("design", marketing_fnum) or marketing_fnum)
    image_format = str(catalog.get("imageFormat", "135-full-frame"))
    if lens_id in FORMAT_OVERRIDE:
        image_format, fmt_w, fmt_h = FORMAT_OVERRIDE[lens_id]
    else:
        fmt_w, fmt_h = format_dims(image_format)
    diag = math.hypot(fmt_w, fmt_h)

    # Stop index
    stop_index = -1
    for idx, s in enumerate(raw_surfaces):
        label = str(s.get("label", ""))
        if label.upper() == "STO" or label.upper().startswith("STO") or s.get("isStop"):
            stop_index = idx
            break
    if stop_index < 0:
        # Insert an absorber stop at the narrowest air gap if the file has no explicit STO.
        raise ValueError(f"{lens_id}: no aperture stop surface marked STO")

    # Variable axial gaps (focus groups) override the surface table at the infinity state:
    # `gaps[label].values[0][0]` is the infinity thickness after that surface.
    gap_map = {}
    for label, info in (data.get("gaps") or {}).items():
        values = info.get("values") if isinstance(info, dict) else None
        if isinstance(values, list) and values and isinstance(values[0], list) and values[0]:
            gap_map[str(label)] = float(values[0][0])
        elif isinstance(values, (int, float)):
            gap_map[str(label)] = float(values)
    if isinstance(data.get("gaps"), dict):
        for label, info in data["gaps"].items():
            if isinstance(info, dict) and "value" in info:
                gap_map[str(label)] = float(info["value"])

    max_sd = max(float(s.get("sd", 0) or 0) for s in raw_surfaces) or 12.0
    stop_r = design_focal_catalog / (2.0 * max(design_fnum_catalog, 0.5))

    surfaces = []
    for idx, s in enumerate(raw_surfaces):
        label = str(s.get("label", str(idx + 1)))
        r_raw = s.get("R", "flat")
        if isinstance(r_raw, str):
            radius = 0.0
        else:
            radius = float(r_raw)
        if label in gap_map:
            d = gap_map[label]
        else:
            d = float(s.get("d", 0.0) or 0.0)
        is_stop = idx == stop_index
        sd_raw = s.get("sd")
        if sd_raw is None:
            if is_stop:
                sd = stop_r
            elif idx > 0 and raw_surfaces[idx - 1].get("sd") is not None:
                sd = float(raw_surfaces[idx - 1]["sd"]) * 0.98
            else:
                sd = max_sd * 0.8
        else:
            sd = float(sd_raw)
        nd = None
        vd = None
        medium = s.get("medium")
        if isinstance(medium, (int, float)):
            element = elements.get(int(medium))
            if isinstance(element, dict):
                if element.get("nd") is not None:
                    nd = float(element["nd"])
                if element.get("vd") is not None:
                    vd = float(element["vd"])
        entry = {
            "label": label,
            "radiusMM": radius,
            "thicknessMM": max(d, 0.0) if not is_stop else max(d, 0.0),
            "semiDiameterMM": round(sd, 4),
        }
        if is_stop:
            entry["isStop"] = True
        if nd is not None:
            entry["nd"] = nd
        if vd is not None:
            entry["vd"] = vd
        asph = s.get("asphere")
        if isinstance(asph, dict):
            if asph.get("K") is not None:
                entry["conicK"] = float(asph["K"])
            for k, key in (("A4", "a4"), ("A6", "a6"), ("A8", "a8"), ("A10", "a10"), ("A12", "a12"), ("A14", "a14"), ("A16", "a16")):
                if asph.get(k) is not None:
                    entry[key] = float(asph[k])
        surfaces.append(entry)

    # --- Paraxial ray transfer (y, n*u) to verify EFL against the catalog design focal ---
    y, nu = 1.0, 0.0
    n_before = 1.0
    stop_height = None
    for idx, s in enumerate(surfaces):
        n_after = s.get("nd", 1.0) if not s.get("isStop") else n_before
        if s.get("isStop"):
            n_after = n_before
        R = s["radiusMM"]
        if s.get("isStop"):
            stop_height = y
            # flat stop in air: no refraction
        elif R != 0.0 and abs(n_after - n_before) > 1e-12:
            phi = (n_after - n_before) / R
            nu = nu - phi * y
        y_before = y
        y = y_before + (s["thicknessMM"]) * nu / n_after
        n_before = n_after
    # Trace only through lens surfaces (last surface thickness is BF to image plane) for matrix:
    y, nu = 1.0, 0.0
    n_before = 1.0
    for s in surfaces:
        n_after = n_before if s.get("isStop") else s.get("nd", 1.0)
        R = s["radiusMM"]
        if not s.get("isStop") and R != 0.0 and abs(n_after - n_before) > 1e-12:
            nu = nu - ((n_after - n_before) / R) * y
        if s is not surfaces[-1]:
            y = y + s["thicknessMM"] * nu / n_after
        n_before = n_after
    C = nu / 1.0  # for unit input height y=1, nu_out = C
    efl_paraxial = -1.0 / C if abs(C) > 1e-12 else float("nan")
    bfd_paraxial = -y / C if abs(C) > 1e-12 else float("nan")

    # BFD should be close to the last thickness (image plane distance).
    last_thickness = surfaces[-1]["thicknessMM"]

    eq_focal = design_focal_catalog * (HFOV_35MM_DIAGONAL / diag)
    patent = source.get("patentNumber", "unknown")
    example = (source.get("example") or {}).get("label", "")
    source_file = rel_path.replace("src/lens-data/", "")
    provenance = (
        f"{data.get('name', lens_id)} - {patent} {example}; numeric prescription from Surface & Stop "
        f"({REPO}, {rel_path}); license: {license_info.get('license_note')}"
    )
    if fallback_note:
        provenance += f" FALLBACK: {fallback_note}"

    focus_mode = "infinityOnly"
    gaps = data.get("gaps") or {}
    if gaps:
        focus_mode = "floating" if len(gaps) > 1 else "unit"
    if any(k in str((data.get("focus") or {}).get("description", "")).lower() for k in ("float", "inner focus")):
        focus_mode = "floating"

    character, oval, fringing, vignette, flare = CHARACTER.get(lens_id, (60, 1.0, 35, 50, 35))
    fnum_ratio = clamp((marketing_fnum - 0.95) / 5.0, 0.0, 1.0)
    lens_format = "mediumFormat" if (image_format in ("6x9", "6x7", "6x6", "645", "4x5") or diag > 60.0) else "fullFrame"
    vendor = str(data.get("maker", "")).strip()
    name = str(data.get("name", lens_id)).strip()
    engraving = name if len(name) <= 34 else name[:33].rstrip() + "…"

    optical_psf = {
        "locaShiftDiopters": round(0.10 + 0.35 * fnum_ratio + (0.08 if character > 80 else 0.0), 3),
        "lateralCACornerPx": round(0.8 + 2.6 * (character / 100.0) + (1.2 if fringing > 42 else 0.0), 2),
        "frontBaffleClip": round(clamp(0.42 + 0.30 * (vignette / 100.0), 0.0, 1.0), 3),
        "rearBaffleClip": round(clamp(0.34 + 0.28 * (vignette / 100.0), 0.0, 1.0), 3),
        "sphericalAberration": round(0.08 + 0.38 * (character / 100.0), 3),
        "comaStrength": round(0.06 + 0.30 * (fringing / 100.0), 3),
        "astigmatismRatio": round(1.0 + 0.22 * (character / 100.0), 3),
    }
    finishing = {
        "vignetteCos4Weight": round(0.40 + 0.30 * (vignette / 100.0), 3),
        "mechanicalVignetteK1": round(0.10 + 0.32 * (vignette / 100.0), 3),
        "mechanicalVignetteK2": round(0.08 + 0.20 * (vignette / 100.0), 3),
        "glassTintRGB": [0.992, 1.0, 1.012] if vendor.lower() in ("leica", "carl zeiss", "zeiss", "schneider-kreuznach") else [1.0, 0.998, 0.988],
        "veilingGlareStrength": round(0.04 + 0.26 * (flare / 100.0), 3),
        "veilingGlareStreak": round(0.01 + 0.06 * (flare / 100.0), 3),
        "distortionK1": round(-0.012 if marketing_focal <= 28 else 0.004, 4),
        "distortionK2": round(0.004 if marketing_focal <= 28 else -0.001, 4),
    }
    if marketing_focal <= 28.0:
        # Slice 9D-Fix-1: align ultra-wide Stage 21 falloff 1:1 with the live Metal viewfinder's
        # character-driven vignette (`vig = 1 - w*(0.26 r^2 + 0.20 r^4)`, parameterized by
        # `characterOverrides.vignette`) instead of the bare cos^4(theta) field-angle term, which
        # crushes 12–28mm corners far darker than the live preview and sibling 28mm lenses.
        live_w = clamp(0.22 + 0.62 * (vignette / 100.0), 0.0, 1.0)
        finishing["vignetteCos4Weight"] = 0.0
        finishing["mechanicalVignetteK1"] = round(live_w * 0.26, 3)
        finishing["mechanicalVignetteK2"] = round(live_w * 0.20, 3)
    overrides = {
        "character": character,
        "anamorphicOval": oval,
        "fringing": fringing,
        "vignette": vignette,
        "flare": flare,
    }
    profile = {
        "id": lens_id,
        "displayName": f"{vendor} {name}" if vendor and vendor.lower() not in name.lower() else name,
        "engravingLabel": engraving,
        "format": lens_format,
        "physicalFocalLengthMM": marketing_focal,
        "physicalMinAperture": marketing_fnum,
        "equivalentFocalLength35mm": round(eq_focal, 2),
        "equivalentMinAperture": marketing_fnum,
        "maxAperture": float((data.get("aperture") or {}).get("maxFNumber", 22.0)),
        "defaultAperture": marketing_fnum,
        "aspectRatioGuide": "4:3" if lens_format == "mediumFormat" else "3:2",
        "bladeCount": int((data.get("aperture") or {}).get("blades", 9)),
        "opticalPSF": optical_psf,
        "finishing": finishing,
        "characterOverrides": overrides,
        "prescription": {
            "patentId": f"{patent} {example}".strip(),
            "provenance": provenance,
            "formatWidthMM": fmt_w,
            "formatHeightMM": fmt_h,
            "designEFLMm": round(design_focal_catalog, 4),
            "designFNumber": round(design_fnum_catalog, 4),
            "stopSurfaceIndex": stop_index,
            "focusMode": focus_mode,
            "surfaces": surfaces,
        },
    }
    diagnostics = {
        "id": lens_id,
        "sourceFile": rel_path,
        "patentId": patent,
        "imageFormat": image_format,
        "designEFLMmCatalog": design_focal_catalog,
        "eflParaxialMM": efl_paraxial,
        "eflErrorPct": abs(efl_paraxial - design_focal_catalog) / design_focal_catalog * 100.0 if design_focal_catalog else 999.0,
        "bfdParaxialMM": bfd_paraxial,
        "lastThicknessMM": last_thickness,
        "equivalentFocal35mm": eq_focal,
        "surfaceCount": len(surfaces),
        "stopSurfaceIndex": stop_index,
        "focusMode": focus_mode,
        "fallback": fallback_note,
    }
    return profile, diagnostics


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--out", default=str(OUT_DIR))
    args = parser.parse_args()

    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    out_dir = pathlib.Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    license_info = check_license(args.offline)

    report = {"repo": REPO, "branch": BRANCH, "licenseCheck": license_info, "lenses": []}
    failures = []
    for lens_id, rel_path, fallback_note in LENS_TABLE:
        try:
            text, origin = fetch_lens_file(rel_path, args.offline)
            data = parse_lens_data(text)
            profile, diag = convert_lens(lens_id, rel_path, data, license_info, fallback_note)
            diag["origin"] = origin
            report["lenses"].append(diag)
            if diag["eflErrorPct"] > 5.0:
                failures.append(f"{lens_id}: paraxial EFL {diag['eflParaxialMM']:.3f} vs catalog {diag['designEFLMmCatalog']:.3f} ({diag['eflErrorPct']:.1f}% > 5%)")
            if not args.check:
                out_path = out_dir / f"{lens_id}.json"
                out_path.write_text(json.dumps(profile, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
            print(
                f"{lens_id:34s} f={diag['eflParaxialMM']:8.3f}mm (catalog {diag['designEFLMmCatalog']:7.3f}) "
                f"err={diag['eflErrorPct']:5.2f}%  eq35={diag['equivalentFocal35mm']:6.1f}mm  surfaces={diag['surfaceCount']:2d}  "
                f"stop=#{diag['stopSurfaceIndex']:2d}  {diag['focusMode']}"
            )
        except Exception as exc:
            failures.append(f"{lens_id}: {exc}")
            print(f"FAIL {lens_id}: {exc}")
    report["failures"] = failures
    if not args.check:
        REPORT_PATH.parent.mkdir(parents=True, exist_ok=True)
        REPORT_PATH.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"\nGenerated {len(report['lenses'])}/{len(LENS_TABLE)} lens profiles; failures={len(failures)}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
