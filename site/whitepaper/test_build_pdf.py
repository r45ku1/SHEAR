#!/usr/bin/env python3
"""Behavioural checks of build_pdf.py, standard library only (CA-3555dd16 N1 and the header nit).

fpdf is not needed: a stub stands in for it, so CI runs this with plain python3:
  python3 site/whitepaper/test_build_pdf.py

- parse() stops on a line no block takes (a #### heading, #3) instead of looping or dropping it;
  each case runs in a thread with a time limit, so a parse that loops fails rather than hangs.
- to_html() refuses a block kind it cannot render.
- build_pdf() sets the running-header version from the md version line, and the header prints it.
"""
from __future__ import annotations

import sys
import threading
import types
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


class _StubFPDF:
    """Records the calls build_pdf() makes; renders nothing and writes no file."""

    def __init__(self, *args, **kwargs):
        self.cells = []
        self.page = 0
        self.outputs = []

    def page_no(self):
        return self.page

    def cell(self, w, h, text="", **kwargs):
        self.cells.append(text)

    def output(self, name):
        self.outputs.append(name)

    def add_page(self, *a, **k):
        self.page += 1

    def __getattr__(self, name):
        return lambda *a, **k: None


def _install_stub():
    fpdf = types.ModuleType("fpdf")
    fpdf.FPDF = _StubFPDF
    enums = types.ModuleType("fpdf.enums")
    enums.XPos = types.SimpleNamespace(LMARGIN="LMARGIN")
    enums.YPos = types.SimpleNamespace(NEXT="NEXT")
    fonts = types.ModuleType("fpdf.fonts")
    fonts.TextStyle = lambda **kw: kw
    sys.modules.update({"fpdf": fpdf, "fpdf.enums": enums, "fpdf.fonts": fonts})


_install_stub()
sys.path.insert(0, str(HERE))
import build_pdf as bp  # noqa: E402


def run_limited(fn, seconds=5.0):
    """Run fn in a daemon thread; return ('raised', exc), ('returned', value) or ('timeout', None)."""
    box = {}

    def target():
        try:
            box["r"] = ("returned", fn())
        except BaseException as e:  # SystemExit included
            box["r"] = ("raised", e)

    th = threading.Thread(target=target, daemon=True)
    th.start()
    th.join(seconds)
    return box.get("r", ("timeout", None))


class ParseStops(unittest.TestCase):
    def assert_stops(self, md):
        kind, val = run_limited(lambda: bp.parse(md))
        self.assertNotEqual(kind, "timeout", f"parse() loops on {md!r}")
        self.assertEqual(kind, "raised", f"parse() took {md!r} without stopping: {val!r}")
        self.assertIsInstance(val, SystemExit)
        self.assertIn("no block takes", str(val))

    def test_level_four_heading_stops(self):
        self.assert_stops("# T\n\n#### Note\n")

    def test_hash_digit_line_stops(self):
        self.assert_stops("# T\n\n#3 rule\n")

    def test_the_committed_paper_parses(self):
        md = (HERE / "whitepaper.md").read_text(encoding="utf-8").replace("\r\n", "\n")
        kind, val = run_limited(lambda: bp.parse(md))
        self.assertEqual(kind, "returned", val)
        self.assertTrue(any(k == "h2" for k, _ in val))


class ToHtmlRefuses(unittest.TestCase):
    def test_unknown_block_stops(self):
        for for_pdf in (False, True):
            with self.assertRaises(SystemExit) as cm:
                bp.to_html([("zz", "")], for_pdf)
            self.assertIn("unknown block", str(cm.exception))


class SourceLinks(unittest.TestCase):
    # WEB NIT-2 (lane round on 704cc861): a bare https URL in the paper is a link on the page and in the PDF; a
    # github.com URL stays plain text, because the site never links to github.com (test_docs.js chrome test).
    def test_a_bare_url_becomes_a_link(self):
        url = "https://www.moneroinflation.com/fcmp_anatomy"
        self.assertEqual(bp.inline(f'"Anatomy": {url}'), f'"Anatomy": <a href="{url}">{url}</a>')

    def test_a_github_url_stays_text(self):
        url = "https://gist.github.com/kayabaNerve/0e1f7719e5797c826b87249f21ab6f86"
        self.assertEqual(bp.inline(f"the FCMP++ specification: {url}"), f"the FCMP++ specification: {url}")

    def test_a_link_ends_before_trailing_punctuation(self):
        url = "https://example.org/a_b"
        self.assertEqual(bp.inline(f"see {url}."), f'see <a href="{url}">{url}</a>.')


class RunningHeader(unittest.TestCase):
    def test_version_comes_from_the_md_version_line(self):
        md = (HERE / "whitepaper.md").read_text(encoding="utf-8").replace("\r\n", "\n")
        blocks = bp.parse(md)
        first = next(k for k, b in enumerate(blocks) if b[0] == "p")
        subtitle = blocks[first][1]
        self.assertRegex(subtitle, r"^Version \d+(?:\.\d+)+ · ")
        want = subtitle.split(" · ")[0]
        made = []

        class Spy(bp.Paper):
            def __init__(self, *a, **k):
                super().__init__(*a, **k)
                made.append(self)

        saved = (bp.Paper, bp._font_set)
        bp.Paper = Spy
        bp._font_set = lambda: ((Path("r"), Path("b"), Path("i"), Path("bi")), None)
        try:
            bp.build_pdf(blocks[first + 1:], subtitle, "0" * 64)
        finally:
            bp.Paper, bp._font_set = saved
        self.assertEqual(len(made), 1)
        pdf = made[0]
        self.assertEqual(pdf.version, want)
        pdf.cells.clear()
        pdf.page = 2
        pdf.header()
        self.assertEqual(pdf.cells, [f"Shear Whitepaper  ·  {want}"])
        pdf.cells.clear()
        pdf.page = 1
        pdf.header()
        self.assertEqual(pdf.cells, [], "page 1 carries no running header")

    def test_the_paper_is_version_3_3_7_of_18_december_2026(self):
        # WEB P3-1: the ruled text changed after Version 3.0 went live. WEB P2-1 (lane round 15): the round 11-15 text
        # differs from the live Version 3.1 of the same date, so the cover line and the running header said 3.2.
        # C-1115: the branch paper is Version 3.3.7 of 18 December 2026.
        md = (HERE / "whitepaper.md").read_text(encoding="utf-8").replace("\r\n", "\n")
        subtitle = next(b for b in bp.parse(md) if b[0] == "p")[1]
        self.assertEqual(subtitle, "Version 3.3.7 · 18 December 2026 · shear.digital")
        self.assertNotIn("Version 3.1", md)
        pdf = bp.Paper()
        pdf.version = subtitle.split(" · ")[0].strip()
        pdf.page = 2
        pdf.header()
        self.assertEqual(pdf.cells, ["Shear Whitepaper  ·  Version 3.3.7"])
        page = (HERE / "index.html").read_text(encoding="utf-8")
        self.assertIn('<span class="chip">Version 3.3.7</span>', page)
        self.assertIn('<div class="k">Publication date</div><div class="v">18 December 2026</div>', page)
        self.assertNotIn("Version 3.0", page)
        self.assertNotIn("Version 3.1", page)


if __name__ == "__main__":
    unittest.main(verbosity=2)
