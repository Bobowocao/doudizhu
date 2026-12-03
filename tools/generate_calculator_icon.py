#!/usr/bin/env python3
"""Generate non-transparent RGB dark iOS Calculator AppIcon.appiconset for v0.9.5 camouflage."""

from __future__ import annotations

import json
from pathlib import Path

from PIL import Image, ImageDraw

PROJECT_ROOT = Path(__file__).resolve().parent.parent
APPICON_DIR = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"
ASSETS_DIR = APPICON_DIR.parent

ICON_SPECS = [
    ("iphone", "20x20", "2x", 40),
    ("iphone", "20x20", "3x", 60),
    ("iphone", "29x29", "2x", 58),
    ("iphone", "29x29", "3x", 87),
    ("iphone", "40x40", "2x", 80),
    ("iphone", "40x40", "3x", 120),
    ("iphone", "60x60", "2x", 120),
    ("iphone", "60x60", "3x", 180),
    ("ios-marketing", "1024x1024", "1x", 1024),
]


def render_calculator_master(size: int = 1024) -> Image.Image:
    """Render classic iOS dark calculator silhouette on opaque RGB canvas (no alpha channel)."""
    img = Image.new("RGB", (size, size), (14, 15, 18))
    draw = ImageDraw.Draw(img)

    # Subtle vertical dark gradient
    for y in range(size):
        t = y / max(1, size - 1)
        r = int(20 - 8 * t)
        g = int(21 - 8 * t)
        b = int(25 - 9 * t)
        draw.line([(0, y), (size, y)], fill=(r, g, b))

    pad_x = int(size * 0.145)
    pad_top = int(size * 0.115)
    display_h = int(size * 0.215)
    display_r = int(size * 0.045)

    # Top dark-charcoal LCD strip
    draw.rounded_rectangle(
        [pad_x, pad_top, size - pad_x, pad_top + display_h],
        radius=display_r,
        fill=(34, 36, 42),
    )
    # Right-aligned white "0" bar / indicator inside display
    seg_w = int(size * 0.11)
    seg_h = int(size * 0.085)
    seg_x1 = size - pad_x - int(size * 0.065)
    seg_x0 = seg_x1 - seg_w
    seg_y1 = pad_top + display_h - int(size * 0.055)
    seg_y0 = seg_y1 - seg_h
    draw.rounded_rectangle(
        [seg_x0, seg_y0, seg_x1, seg_y1],
        radius=int(seg_h * 0.45),
        outline=(235, 238, 244),
        width=max(4, int(size * 0.022)),
    )

    # 3 rows x 3 cols stylized keypad matching iOS dark calculator colors
    grid_top = pad_top + display_h + int(size * 0.065)
    grid_w = size - pad_x * 2
    gap = int(size * 0.046)
    cols = 3
    btn_d = int((grid_w - gap * (cols - 1)) / cols)

    light_gray = (165, 165, 165)
    dark_gray = (56, 56, 60)
    orange = (255, 159, 10)

    # Row 0: AC, +/-, ÷ (light gray, light gray, orange)
    # Row 1: 7, 8, × (dark gray, dark gray, orange)
    # Row 2: 0-pill across cols 0-1 + = (dark gray pill, orange circle)
    colors_row0 = [light_gray, light_gray, orange]
    colors_row1 = [dark_gray, dark_gray, orange]

    for col in range(3):
        x0 = pad_x + col * (btn_d + gap)
        y0 = grid_top
        draw.ellipse([x0, y0, x0 + btn_d, y0 + btn_d], fill=colors_row0[col])

        y1 = grid_top + btn_d + gap
        draw.ellipse([x0, y1, x0 + btn_d, y1 + btn_d], fill=colors_row1[col])

    # Bottom row: wide pill (col 0..1) + orange equals circle (col 2)
    y2 = grid_top + 2 * (btn_d + gap)
    pill_x0 = pad_x
    pill_x1 = pad_x + btn_d * 2 + gap
    draw.rounded_rectangle([pill_x0, y2, pill_x1, y2 + btn_d], radius=btn_d // 2, fill=dark_gray)

    eq_x0 = pad_x + 2 * (btn_d + gap)
    draw.ellipse([eq_x0, y2, eq_x0 + btn_d, y2 + btn_d], fill=orange)

    # White equals bars on orange circle
    bar_w = int(btn_d * 0.48)
    bar_h = max(3, int(btn_d * 0.11))
    bx0 = eq_x0 + (btn_d - bar_w) // 2
    by_mid = y2 + btn_d // 2
    offset_y = max(3, int(btn_d * 0.11))
    draw.rounded_rectangle([bx0, by_mid - offset_y - bar_h, bx0 + bar_w, by_mid - offset_y], radius=bar_h // 2, fill=(255, 255, 255))
    draw.rounded_rectangle([bx0, by_mid + offset_y, bx0 + bar_w, by_mid + offset_y + bar_h], radius=bar_h // 2, fill=(255, 255, 255))

    return img


def main() -> int:
    APPICON_DIR.mkdir(parents=True, exist_ok=True)
    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    (ASSETS_DIR / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )

    master = render_calculator_master(1024)
    seen_files: dict[tuple[str, str], str] = {}
    images_meta: list[dict[str, str]] = []

    for idiom, pt_size, scale, px in ICON_SPECS:
        filename = f"AppIcon-{px}.png"
        out_path = APPICON_DIR / filename
        if (idiom, filename) not in seen_files:
            resized = master.resize((px, px), Image.Resampling.LANCZOS).convert("RGB")
            assert resized.mode == "RGB", f"Expected RGB mode without alpha, got {resized.mode}"
            resized.save(out_path, format="PNG", optimize=True)
            seen_files[(idiom, filename)] = filename
        images_meta.append(
            {
                "filename": filename,
                "idiom": idiom,
                "scale": scale,
                "size": pt_size,
            }
        )

    contents = {
        "images": images_meta,
        "info": {"author": "xcode", "version": 1},
    }
    (APPICON_DIR / "Contents.json").write_text(
        json.dumps(contents, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"[DONE] Generated {len(seen_files)} RGB AppIcon PNGs in {APPICON_DIR}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
