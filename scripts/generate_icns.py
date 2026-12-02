#!/usr/bin/env python3
"""Generate macOS AppIcon_1024.png, AppIcon.iconset/*, and AppIcon.icns from app/Resources/AppIcon.svg.

Uses Chrome Headless (--headless=new --default-background-color=00000000) for deterministic vector
rasterization (zero PIL primitive drawing) and macOS native `sips` + `iconutil` for crisp packaging.
"""
import sys

sys.dont_write_bytecode = True

import os
import shutil
import subprocess
import tempfile
from pathlib import Path

CHROME_BIN = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

ICON_SIZES = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]


def rasterize_svg_via_chrome(svg_path: Path, out_png: Path, size: int = 1024) -> None:
    if not Path(CHROME_BIN).exists():
        raise RuntimeError(f"Google Chrome not found at {CHROME_BIN}")

    svg_markup = svg_path.read_text(encoding="utf-8")
    html = f"""<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  html, body {{
    margin: 0;
    padding: 0;
    width: {size}px;
    height: {size}px;
    background: transparent;
    overflow: hidden;
  }}
  svg {{
    display: block;
    width: {size}px;
    height: {size}px;
  }}
</style>
</head>
<body>
{svg_markup}
</body>
</html>
"""
    with tempfile.TemporaryDirectory(prefix="grive_icon_render_") as tmpdir:
        tmp = Path(tmpdir)
        html_path = tmp / "icon_render.html"
        profile_dir = tmp / "chrome_profile"
        html_path.write_text(html, encoding="utf-8")

        cmd = [
            CHROME_BIN,
            "--headless=new",
            "--disable-gpu",
            "--hide-scrollbars",
            "--default-background-color=00000000",
            "--force-device-scale-factor=1",
            f"--window-size={size},{size}",
            f"--user-data-dir={profile_dir}",
            f"--screenshot={out_png}",
            html_path.as_uri(),
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
        if res.returncode != 0 or not out_png.exists():
            raise RuntimeError(
                f"Chrome Headless render failed (rc={res.returncode}): {res.stderr}"
            )


def build_iconset_and_icns(resources_dir: Path) -> None:
    svg_path = resources_dir / "AppIcon.svg"
    png_1024 = resources_dir / "AppIcon_1024.png"
    iconset_dir = resources_dir / "AppIcon.iconset"
    icns_path = resources_dir / "AppIcon.icns"

    if not svg_path.exists():
        raise FileNotFoundError(f"Missing SVG master: {svg_path}")

    print(f"1. Rasterizing {svg_path.name} -> {png_1024.name} via Chrome Headless (1024x1024 transparent)...")
    rasterize_svg_via_chrome(svg_path, png_1024, size=1024)

    if iconset_dir.exists():
        shutil.rmtree(iconset_dir)
    iconset_dir.mkdir(parents=True, exist_ok=True)

    print("2. Generating 10-resolution macOS AppIcon.iconset via native sips...")
    for filename, px in ICON_SIZES:
        dst = iconset_dir / filename
        if px == 1024:
            shutil.copy2(png_1024, dst)
        else:
            subprocess.run(
                ["sips", "-z", str(px), str(px), str(png_1024), "--out", str(dst)],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )

    print(f"3. Packaging {icns_path.name} via macOS iconutil...")
    subprocess.run(
        ["iconutil", "-c", "icns", str(iconset_dir), "-o", str(icns_path)],
        check=True,
    )
    print(f"Done: {icns_path} ({icns_path.stat().st_size:,} bytes)")


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    resources_dir = repo_root / "app" / "Resources"
    build_iconset_and_icns(resources_dir)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
