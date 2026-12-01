#!/usr/bin/env python3
"""Render captured command output as a terminal-style PNG.

Evidence has to be reproducible and honest, so this renderer only draws text
that was already captured from a real run: it never invents output. The
command shown in the image is passed in, and the body is the captured file.

Usage:
    render-evidence.py --command 'lab-storage-report' \
        --input out.txt --output docs/evidence/B06/01-report.png \
        [--title 'nc-server — B06 report'] [--max-width 1200]

Requires Pillow and DejaVu Sans Mono (both present on the lab host).
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:  # pragma: no cover - environment error, not logic
    sys.exit("error: Pillow is required (python3 -m pip install pillow)")

REGULAR = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"

BG = "#0d1117"
BAR = "#161b22"
BORDER = "#30363d"
TEXT = "#c9d1d9"
MUTED = "#8b949e"
GREEN = "#3fb950"
YELLOW = "#d29922"
RED = "#f85149"
BLUE = "#58a6ff"

STATUS_COLORS = {"OK": GREEN, "WARN": YELLOW, "CRIT": RED}


def load_font(path: str, size: int) -> ImageFont.FreeTypeFont:
    try:
        return ImageFont.truetype(path, size)
    except OSError:
        sys.exit(f"error: font not found: {path}")


def wrap_line(text: str, font: ImageFont.FreeTypeFont, max_px: int) -> list[str]:
    """Greedy character wrap that keeps leading indentation on continuations."""
    if not text:
        return [""]
    if font.getlength(text) <= max_px:
        return [text]
    indent = text[: len(text) - len(text.lstrip(" "))]
    out: list[str] = []
    rest = text
    while rest:
        if font.getlength(rest) <= max_px:
            out.append(rest)
            break
        cut = len(rest)
        while cut > 1 and font.getlength(rest[:cut]) > max_px:
            cut -= 1
        # Prefer a space break, but do not walk back into the indentation.
        space = rest.rfind(" ", 0, cut)
        if space > len(indent):
            cut = space
        out.append(rest[:cut].rstrip())
        rest = indent + rest[cut:].lstrip()
    return out


def color_for(line: str) -> tuple[str, str | None, str]:
    """Return (color, leading token color, rest color) for a captured line."""
    stripped = line.lstrip()
    if stripped.startswith("PASS "):
        return GREEN, None, GREEN
    if stripped.startswith("FAIL "):
        return RED, None, RED
    if stripped.startswith("error:"):
        return RED, None, RED
    if stripped in {"COULD NOT READ", "UNREACHABLE"}:
        return YELLOW, None, YELLOW
    if stripped.startswith(("OK ", "WARN ", "CRIT ")):
        token = stripped.split(maxsplit=1)[0]
        return TEXT, STATUS_COLORS[token], TEXT
    if '"status": "OK"' in line or "'status': 'OK'" in line:
        return GREEN, None, GREEN
    if '"status": "WARN"' in line:
        return YELLOW, None, YELLOW
    if '"status": "CRIT"' in line:
        return RED, None, RED
    return TEXT, None, TEXT


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--command", required=True, help="command whose output was captured")
    ap.add_argument("--input", required=True, help="captured UTF-8 output file")
    ap.add_argument("--output", required=True, help="PNG path to write")
    ap.add_argument("--title", default="lab evidence", help="small title in the title bar")
    ap.add_argument("--max-width", type=int, default=1200, help="maximum image width in px")
    ap.add_argument("--font-size", type=int, default=15, help="body font size in px")
    args = ap.parse_args()

    src = Path(args.input)
    if not src.is_file():
        sys.exit(f"error: input not found: {src}")
    raw = src.read_text(encoding="utf-8", errors="replace").replace("\t", "    ")
    lines = raw.rstrip("\n").split("\n")

    body_font = load_font(REGULAR, args.font_size)
    bold_font = load_font(BOLD, args.font_size)
    title_font = load_font(REGULAR, 12)

    pad = 26
    chrome = 44
    line_h = int(args.font_size * 1.55)
    wrap_px = args.max_width - 2 * pad

    # The command is the first line, styled as a prompt.
    cmd = f"$ {args.command}"
    cmd_lines = wrap_line(cmd, bold_font, wrap_px)
    body_lines: list[str] = []
    for line in lines:
        body_lines.extend(wrap_line(line, body_font, wrap_px))

    widest = max(
        [bold_font.getlength(ln) for ln in cmd_lines]
        + [body_font.getlength(ln) for ln in body_lines]
        + [80]
    )
    width = max(720, min(args.max_width, int(widest) + 2 * pad))
    height = chrome + pad + (len(cmd_lines) + 1 + len(body_lines)) * line_h + pad

    img = Image.new("RGB", (width, height), BG)
    draw = ImageDraw.Draw(img)
    draw.rounded_rectangle(
        (0, 0, width - 1, height - 1), radius=10, outline=BORDER, width=1
    )
    draw.rectangle((1, 1, width - 2, chrome - 1), fill=BAR)
    for i, color in enumerate(("#ff5f56", "#ffbd2e", "#27c93f")):
        cx = pad + i * 20
        draw.ellipse((cx - 5, chrome // 2 - 5, cx + 5, chrome // 2 + 5), fill=color)
    draw.text((pad + 72, chrome // 2 - 7), args.title, font=title_font, fill=MUTED)

    y = chrome + pad
    for line in cmd_lines:
        draw.text((pad, y), line, font=bold_font, fill=TEXT)
        # Colour the prompt marker itself.
        draw.text((pad, y), "$", font=bold_font, fill=BLUE)
        y += line_h
    y += line_h // 2
    for line in body_lines:
        base, token_color, rest_color = color_for(line)
        if token_color:
            stripped = line.lstrip()
            indent = line[: len(line) - len(stripped)]
            token = stripped.split(maxsplit=1)[0]
            draw.text((pad, y), indent, font=body_font, fill=TEXT)
            x = pad + body_font.getlength(indent)
            draw.text((x, y), token, font=bold_font, fill=token_color)
            x += bold_font.getlength(token)
            draw.text((x, y), stripped[len(token):], font=body_font, fill=rest_color)
        else:
            draw.text((pad, y), line, font=body_font, fill=base)
        y += line_h

    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    img.save(out, "PNG", optimize=True)
    print(f"{out} ({width}x{height}, {os.path.getsize(out)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
