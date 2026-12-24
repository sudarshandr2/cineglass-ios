"""Pytest bootstrap for the CineGlass Windows golden reference suite.

Ensures sibling reference modules (``ref_film_v2``, ``render_psf_chart``,
``ref_optical_23``, ``export_golden_vectors``) are importable regardless of the
working directory pytest is launched from.
"""

from __future__ import annotations

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
