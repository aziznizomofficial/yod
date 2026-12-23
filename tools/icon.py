#!/usr/bin/env python3
"""Draw the app icon: a star pair, violet on black, in exact geometry. Needs Pillow.

    python3 tools/icon.py            writes the app icon, the logo in the app and docs/icon.png
"""
import json
import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
S = 4096  # drawn four times larger, then scaled down for clean edges
LILAC, VIOLET = (168, 130, 255), (108, 49, 227)


def star(center, radius, turn, inner=0.50, tip=0.085, valley=0.05):
    """A five-pointed star with round tips and valleys, as a dense list of points."""
    corners = []
    for i in range(10):
        a = math.pi / 5 * i - math.pi / 2 + math.radians(turn)
        r = radius if i % 2 == 0 else radius * inner
        corners.append((center[0] + r * math.cos(a), center[1] + r * math.sin(a)))
    points = []
    for i in range(10):
        before, corner, after = corners[i - 1], corners[i], corners[(i + 1) % 10]
        r = radius * (tip if i % 2 == 0 else valley)
        u = [((p[0] - corner[0]) / math.dist(p, corner), (p[1] - corner[1]) / math.dist(p, corner)) for p in (before, after)]
        angle = math.acos(u[0][0] * u[1][0] + u[0][1] * u[1][1])
        reach = r / math.tan(angle / 2)  # from the corner to where the arc touches both sides
        middle = (u[0][0] + u[1][0], u[0][1] + u[1][1])
        length = math.hypot(*middle)
        c = (corner[0] + middle[0] / length * r / math.sin(angle / 2), corner[1] + middle[1] / length * r / math.sin(angle / 2))
        start, end = (math.atan2(corner[1] + v[1] * reach - c[1], corner[0] + v[0] * reach - c[0]) for v in u)
        sweep = (end - start + math.pi) % (2 * math.pi) - math.pi
        points += [(c[0] + r * math.cos(start + sweep * k / 24), c[1] + r * math.sin(start + sweep * k / 24)) for k in range(25)]
    return points


def draw(top=LILAC, bottom=VIOLET, background=(0, 0, 0)):
    mask = Image.new("L", (S, S), 0)
    pen = ImageDraw.Draw(mask)
    pen.polygon(star((S * 0.435, S * 0.575), S * 0.345, -6), fill=255)
    pen.polygon(star((S * 0.725, S * 0.245), S * 0.135, 12), fill=255)
    ramp = Image.new("RGB", (1, 256))
    for y in range(256):
        t = max(0, min(1, (y / 255 - 0.15) / 0.7))
        ramp.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    image = Image.new("RGB", (S, S), background)
    image.paste(ramp.resize((S, S), Image.BICUBIC), (0, 0), mask)
    return image.resize((1024, 1024), Image.LANCZOS)


def main():
    icons = ROOT / "app/Resources/Assets.xcassets/AppIcon.appiconset"
    draw().save(icons / "icon.png", optimize=True)
    draw((255, 255, 255), (150, 150, 150)).convert("L").save(icons / "icon-tinted.png", optimize=True)
    base = {"idiom": "universal", "platform": "ios", "size": "1024x1024"}
    contents = {"images": [
        base | {"filename": "icon.png"},
        base | {"filename": "icon.png", "appearances": [{"appearance": "luminosity", "value": "dark"}]},
        base | {"filename": "icon-tinted.png", "appearances": [{"appearance": "luminosity", "value": "tinted"}]},
    ], "info": {"author": "xcode", "version": 1}}
    (icons / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")

    logo = ROOT / "app/Resources/Assets.xcassets/Logo.imageset"
    logo.mkdir(exist_ok=True)
    draw().resize((288, 288), Image.LANCZOS).save(logo / "logo.png", optimize=True)
    (logo / "Contents.json").write_text(json.dumps({"images": [{"idiom": "universal", "filename": "logo.png"}],
                                                    "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")

    # The README shows it with the corners iOS gives it.
    corners = Image.new("L", (1024, 1024), 0)
    ImageDraw.Draw(corners).rounded_rectangle((0, 0, 1023, 1023), radius=230, fill=255)
    icon = draw().convert("RGBA")
    icon.putalpha(corners)
    (ROOT / "docs").mkdir(exist_ok=True)
    icon.resize((256, 256), Image.LANCZOS).save(ROOT / "docs/icon.png", optimize=True)


if __name__ == "__main__":
    main()
