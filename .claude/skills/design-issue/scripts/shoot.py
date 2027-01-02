#!/usr/bin/env python3
"""Take a picture of every static screen of a design, at twice its size.

    python3 shoot.py <design-folder> [screen ...]

Reads <design-folder>/source/canvas.json for the sizes and
<design-folder>/screens/html/*.html for the screens; writes
<design-folder>/screens/<screen>.png. With names, only those screens.
Needs the network: the fonts come from Google Fonts. Uses the first Chromium-based
browser it finds; set DESIGN_BROWSER to the path of another one to use that.
"""
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

BROWSERS = [
    "/Applications/Helium.app/Contents/MacOS/Helium",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "google-chrome",
    "chromium",
    "chromium-browser",
]
SCALE = 2
WORKERS = 8
TIMEOUT_SECONDS = 90


def find_browser():
    chosen = os.environ.get("DESIGN_BROWSER")
    for candidate in [chosen] if chosen else BROWSERS:
        path = shutil.which(candidate)
        if path:
            return path
    sys.exit(f"no browser at DESIGN_BROWSER={chosen}" if chosen
             else "no Chromium-based browser found: set DESIGN_BROWSER to one")


def png_size(path):
    with open(path, "rb") as f:
        return struct.unpack(">II", f.read(24)[16:24])


def shoot(browser, design, name, width, height):
    html = design / "screens" / "html" / f"{name}.html"
    if not html.is_file():
        return f"{name}: no {html}"
    png = design / "screens" / f"{name}.png"
    work = tempfile.mkdtemp()
    try:
        # Written beside the profile first, so a failure leaves the old picture alone.
        shot = Path(work) / "shot.png"
        try:
            subprocess.run(
                [browser, "--headless=new", "--disable-gpu", "--hide-scrollbars",
                 "--no-first-run", "--allow-file-access-from-files",
                 f"--user-data-dir={work}/profile",
                 f"--force-device-scale-factor={SCALE}",
                 "--virtual-time-budget=8000",
                 f"--window-size={width},{height}",
                 f"--screenshot={shot}", html.as_uri()],
                capture_output=True, timeout=TIMEOUT_SECONDS)
        except subprocess.TimeoutExpired:
            return f"{name}: timed out"
        if not shot.is_file():
            return f"{name}: the browser made no picture"
        expected = (width * SCALE, height * SCALE)
        if png_size(shot) != expected:
            return f"{name}: is {png_size(shot)}, expected {expected}"
        png.write_bytes(shot.read_bytes())
    finally:
        # The browser may still be writing to its profile as it closes.
        shutil.rmtree(work, ignore_errors=True)
    return None


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    design = Path(sys.argv[1]).resolve()
    boards = json.loads((design / "source" / "canvas.json").read_text())["boards"]
    sizes = {file.removesuffix(".dc.html"): (round(b["w"]), round(b["h"]))
             for file, b in boards.items()}
    names = sys.argv[2:] or list(sizes)
    unknown = [n for n in names if n not in sizes]
    if unknown:
        sys.exit(f"not in canvas.json: {' '.join(unknown)}")
    browser = find_browser()
    with ThreadPoolExecutor(WORKERS) as pool:
        problems = [p for p in pool.map(lambda n: shoot(browser, design, n, *sizes[n]), names) if p]
    print(f"{len(names) - len(problems)} of {len(names)} pictures in {design / 'screens'}")
    if problems:
        sys.exit("\n".join(problems))


if __name__ == "__main__":
    main()
