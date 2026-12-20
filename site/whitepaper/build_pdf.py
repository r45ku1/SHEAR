#!/usr/bin/env python3
"""Build the Shear whitepaper from whitepaper.md.

whitepaper.md is the single source. This script writes:
  - shear-whitepaper.pdf (A4, serif), and
  - the paper's HTML inside index.html, between the paper:start and paper:end markers.
Both carry the sha256 of whitepaper.md (the PDF in its Keywords, the page in an HTML
comment after paper:start), so site/tests/test_docs.js fails when either is stale. A line
that no block reads (a #### heading, say) stops the build instead of looping or being dropped.

Run from any directory: python site/whitepaper/build_pdf.py
"""
from __future__ import annotations

import hashlib
import html
import re
from pathlib import Path

from fpdf import FPDF
from fpdf.enums import XPos, YPos
from fpdf.fonts import TextStyle

HERE = Path(__file__).resolve().parent
SRC = HERE / "whitepaper.md"
OUT = HERE / "shear-whitepaper.pdf"
PAGE = HERE / "index.html"
START = "<!-- paper:start -->"
END = "<!-- paper:end -->"


def _font_set():
    win = Path(r"C:\Windows\Fonts")
    mac = Path("/System/Library/Fonts/Supplemental")
    linux = Path("/usr/share/fonts/truetype/liberation")
    if (win / "times.ttf").exists():
        serif = (win / "times.ttf", win / "timesbd.ttf", win / "timesi.ttf", win / "timesbi.ttf")
    elif (mac / "Times New Roman.ttf").exists():
        serif = (
            mac / "Times New Roman.ttf",
            mac / "Times New Roman Bold.ttf",
            mac / "Times New Roman Italic.ttf",
            mac / "Times New Roman Bold Italic.ttf",
        )
    elif (linux / "LiberationSerif-Regular.ttf").exists():
        serif = (
            linux / "LiberationSerif-Regular.ttf",
            linux / "LiberationSerif-Bold.ttf",
            linux / "LiberationSerif-Italic.ttf",
            linux / "LiberationSerif-BoldItalic.ttf",
        )
    else:
        raise FileNotFoundError("Times New Roman or Liberation Serif not found")
    if (win / "consola.ttf").exists():
        mono = win / "consola.ttf"
    elif (linux / "LiberationMono-Regular.ttf").exists():
        mono = linux / "LiberationMono-Regular.ttf"
    else:
        mono = None
    return serif, mono


# ---------------------------------------------------------------- markdown


def parse(md: str):
    """Split the Markdown into blocks: (kind, payload)."""
    lines = md.splitlines()
    blocks = []
    i = 0
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
            continue
        if line.startswith("```"):
            body = []
            i += 1
            while i < len(lines) and not lines[i].startswith("```"):
                body.append(lines[i])
                i += 1
            i += 1
            blocks.append(("formula", "\n".join(body).strip()))
            continue
        m = re.match(r"^(#{1,3}) (.*)$", line)
        if m:
            blocks.append((f"h{len(m.group(1))}", m.group(2).strip()))
            i += 1
            continue
        if line.startswith("|"):
            rows = []
            while i < len(lines) and lines[i].startswith("|"):
                cells = [c.strip() for c in lines[i].strip().strip("|").split("|")]
                if not all(re.fullmatch(r":?-{3,}:?", c) for c in cells):
                    rows.append(cells)
                i += 1
            blocks.append(("table", rows))
            continue
        if re.match(r"^- ", line):
            items = []
            while i < len(lines) and re.match(r"^- ", lines[i]):
                items.append(lines[i][2:].strip())
                i += 1
            blocks.append(("ul", items))
            continue
        if re.match(r"^\d+\. ", line):
            items = []
            while i < len(lines) and re.match(r"^\d+\. ", lines[i]):
                items.append(re.sub(r"^\d+\. ", "", lines[i]).strip())
                i += 1
            blocks.append(("ol", items))
            continue
        para = []
        while i < len(lines) and lines[i].strip() and not re.match(r"^(#|\||- |\d+\. |```)", lines[i]):
            para.append(lines[i].strip())
            i += 1
        if not para:
            # A line that starts like a block but is none (#### Note, #3): stop, never loop or drop it.
            raise SystemExit(f"whitepaper.md line {i + 1}: no block takes {line[:40]!r}")
        blocks.append(("p", " ".join(para)))
    return blocks


def _link(m: re.Match) -> str:
    url = m.group(0)
    # The site never links to github.com (site/tests/test_docs.js): such a URL stays plain text.
    if re.match(r"https://([a-z0-9-]+\.)*github\.com(/|$)", url):
        return url
    return f'<a href="{url}">{url}</a>'


def inline(text: str) -> str:
    """Markdown inline marks to HTML: **bold**, `code`, 10^11 superscripts, bare https URLs as links."""
    out = html.escape(text, quote=False)
    out = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", out)
    out = re.sub(r"`(.+?)`", r"<code>\1</code>", out)
    out = re.sub(r"(\d)\^(\d+)", r"\1<sup>\2</sup>", out)
    out = re.sub(r"https://[^\s<]*[^\s<.,;:)]", _link, out)
    return out


def slug(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def to_html(blocks, for_pdf: bool) -> str:
    parts = []
    for kind, data in blocks:
        if kind == "h1":
            continue  # the page and the PDF set their own title
        if kind in ("h2", "h3"):
            if for_pdf:
                parts.append(f"<{kind}>{inline(data)}</{kind}>")
            else:
                parts.append(f'<{kind} id="{slug(data)}">{inline(data)}</{kind}>')
        elif kind == "p":
            parts.append(f"<p>{inline(data)}</p>")
        elif kind == "formula":
            parts.append(f'<p class="formula" align="center"><i>{inline(data)}</i></p>')
        elif kind in ("ul", "ol"):
            items = "".join(f"<li>{inline(x)}</li>" for x in data)
            parts.append(f"<{kind}>{items}</{kind}>")
        elif kind == "table":
            head, *rows = data
            if for_pdf:
                # Column widths follow the longest text in each column, with a floor so short columns stay legible.
                weights = [max(8, min(60, max(len(r[i]) for r in data))) for i in range(len(head))]
                total = sum(weights)
                th = "".join(
                    f'<th width="{round(100 * w / total)}%" align="left">{inline(c)}</th>' for c, w in zip(head, weights)
                )
                body = "".join(
                    "<tr>" + "".join(f'<td align="left">{inline(c)}</td>' for c in r) + "</tr>" for r in rows
                )
            else:
                th = "".join(f"<th>{inline(c)}</th>" for c in head)
                body = "".join("<tr>" + "".join(f"<td>{inline(c)}</td>" for c in r) + "</tr>" for r in rows)
            if for_pdf:
                parts.append(f'<table width="100%"><thead><tr>{th}</tr></thead><tbody>{body}</tbody></table>')
            else:
                parts.append(f'<div class="table-wrap"><table><thead><tr>{th}</tr></thead><tbody>{body}</tbody></table></div>')
        else:
            raise SystemExit(f"unknown block {kind!r}: build_pdf.py renders h1-h3, p, formula, ul, ol and table only")
    return "\n".join(parts)


# ---------------------------------------------------------------- pdf


class Paper(FPDF):
    version = ""

    def header(self):
        if self.page_no() == 1:
            return
        self.set_font("ShearSerif", "I", 9)
        self.set_text_color(90, 90, 90)
        self.set_y(8)
        self.cell(0, 6, f"Shear Whitepaper  ·  {self.version}", align="C")
        self.set_draw_color(180, 180, 180)
        self.line(25, 15, 210 - 25, 15)
        self.set_y(20)
        self.set_text_color(0, 0, 0)

    def footer(self):
        self.set_y(-16)
        self.set_font("ShearSerif", "", 9)
        self.set_text_color(90, 90, 90)
        self.cell(0, 8, str(self.page_no()), align="C")
        self.set_text_color(0, 0, 0)


def build_pdf(blocks, subtitle: str, digest: str):
    serif, mono = _font_set()
    pdf = Paper(format="A4")
    pdf.version = subtitle.split(" · ")[0].strip()
    pdf.set_margins(25, 20, 25)
    pdf.set_auto_page_break(True, 22)
    pdf.add_font("ShearSerif", "", str(serif[0]))
    pdf.add_font("ShearSerif", "B", str(serif[1]))
    pdf.add_font("ShearSerif", "I", str(serif[2]))
    pdf.add_font("ShearSerif", "BI", str(serif[3]))
    code_font = "ShearSerif"
    if mono:
        pdf.add_font("ShearMono", "", str(mono))
        code_font = "ShearMono"
    pdf.set_title("Shear Whitepaper")
    pdf.set_author("Shear project")
    pdf.set_subject("Shear: a private, CPU-mined proof-of-work cryptocurrency")
    pdf.set_keywords(f"whitepaper.md sha256 {digest}")
    pdf.add_page()

    pdf.set_font("ShearSerif", "B", 24)
    pdf.ln(14)
    pdf.cell(0, 12, "Shear", align="C", new_x=XPos.LMARGIN, new_y=YPos.NEXT)
    pdf.set_font("ShearSerif", "I", 13)
    pdf.cell(0, 8, "SHE is private", align="C", new_x=XPos.LMARGIN, new_y=YPos.NEXT)
    pdf.ln(2)
    pdf.set_font("ShearSerif", "", 10.5)
    pdf.set_text_color(70, 70, 70)
    pdf.cell(0, 6, subtitle, align="C", new_x=XPos.LMARGIN, new_y=YPos.NEXT)
    pdf.set_text_color(0, 0, 0)
    pdf.ln(6)

    black = (0, 0, 0)
    styles = {
        "h2": TextStyle(font_family="ShearSerif", font_style="B", font_size_pt=14, color=black, t_margin=6, b_margin=2),
        "h3": TextStyle(font_family="ShearSerif", font_style="B", font_size_pt=11.5, color=black, t_margin=4, b_margin=1),
        "code": TextStyle(font_family=code_font, font_size_pt=10),
    }
    pdf.set_font("ShearSerif", "", 11)
    pdf.write_html(
        to_html(blocks, for_pdf=True),
        font_family="ShearSerif",
        li_prefix_color=black,
        tag_styles=styles,
    )
    pdf.output(str(OUT))


# ---------------------------------------------------------------- page


def build_page(blocks, digest: str):
    page = PAGE.read_text(encoding="utf-8")
    if START not in page or END not in page:
        raise SystemExit(f"{PAGE.name} is missing the {START} / {END} markers")
    head, rest = page.split(START, 1)
    _, tail = rest.split(END, 1)
    body = to_html(blocks, for_pdf=False)
    stamp = f"<!-- built from whitepaper.md sha256 {digest} -->"
    PAGE.write_text(f"{head}{START}\n{stamp}\n{body}\n      {END}{tail}", encoding="utf-8", newline="\n")


def main():
    # The digest is of the LF text, as committed (a Windows checkout may hold CRLF).
    md = SRC.read_bytes().decode("utf-8").replace("\r\n", "\n")
    digest = hashlib.sha256(md.encode("utf-8")).hexdigest()
    blocks = parse(md)
    first = next(k for k, b in enumerate(blocks) if b[0] == "p")
    subtitle = blocks[first][1]
    # The first paragraph is the version line; it sits under the title, not in the body.
    body_blocks = blocks[:first] + blocks[first + 1:]
    build_pdf(body_blocks, subtitle, digest)
    build_page(body_blocks, digest)
    print(f"wrote {OUT.name} ({OUT.stat().st_size} bytes) and {PAGE.name}")


if __name__ == "__main__":
    main()
