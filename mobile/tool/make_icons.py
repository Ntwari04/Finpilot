"""Draws the FinPilot app icon and writes every Android and iOS size. Run from mobile/: python tool/make_icons.py

Needs Pillow. The mark is a pilot's navigation arrow climbing up and to the right, in the app's greens.
"""

import json
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
SIZE = 2048
BACKGROUND = (5, 7, 6)
GLOW = (22, 83, 47)
LIGHT = (62, 232, 158)
PRIMARY = (0, 200, 120)
SECONDARY = (22, 138, 80)


def background():
    image = Image.new("RGB", (SIZE, SIZE), BACKGROUND)
    glow = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(glow).ellipse(
        [-0.15 * SIZE, -0.45 * SIZE, 1.15 * SIZE, 0.75 * SIZE], fill=255
    )
    glow = glow.filter(ImageFilter.GaussianBlur(SIZE * 0.17))
    image.paste(Image.new("RGB", image.size, GLOW), (0, 0), glow)
    return image


def gradient(top, bottom):
    column = Image.new("RGB", (1, SIZE))
    for y in range(SIZE):
        t = y / (SIZE - 1)
        column.putpixel(
            (0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom))
        )
    return column.resize((SIZE, SIZE))


def mark():
    """The arrow on a transparent canvas: two halves of a folded dart, lit from the upper left."""
    tip, left, notch, bottom = (0.79, 0.21), (0.17, 0.46), (0.47, 0.53), (0.54, 0.83)
    layer = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    for points, colours in (
        ((tip, left, notch), (LIGHT, PRIMARY)),
        ((tip, notch, bottom), (PRIMARY, SECONDARY)),
    ):
        shape = Image.new("L", (SIZE, SIZE), 0)
        ImageDraw.Draw(shape).polygon([(x * SIZE, y * SIZE) for x, y in points], fill=255)
        layer.paste(gradient(*colours), (0, 0), shape)
    return layer


def scaled(layer, factor):
    side = round(SIZE * factor)
    canvas = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    offset = (SIZE - side) // 2
    canvas.paste(layer.resize((side, side), Image.LANCZOS), (offset, offset))
    return canvas


def flat(art):
    image = background()
    image.paste(art, (0, 0), art)
    return image


def save(image, path, side):
    path.parent.mkdir(parents=True, exist_ok=True)
    image.resize((side, side), Image.LANCZOS).save(path, optimize=True)


def main():
    art = mark()
    full = flat(art)

    # iOS: square and fully opaque; the system rounds the corners.
    iconset = ROOT / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    for entry in json.loads((iconset / "Contents.json").read_text())["images"]:
        points = float(entry["size"].split("x")[0])
        save(full, iconset / entry["filename"], round(points * int(entry["scale"][0])))

    # Android: a rounded square for Android 7, and an adaptive icon (108dp, art kept in the middle) from 8.
    rounded = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(rounded).rounded_rectangle([0, 0, SIZE, SIZE], SIZE * 0.22, fill=255)
    legacy = full.convert("RGBA")
    legacy.putalpha(ImageChops.multiply(legacy.getchannel("A"), rounded))
    foreground = scaled(art, 0.72)
    res = ROOT / "android/app/src/main/res"
    for name, factor in {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}.items():
        folder = res / f"mipmap-{name}"
        save(legacy, folder / "ic_launcher.png", round(48 * factor))
        save(foreground, folder / "ic_launcher_foreground.png", round(108 * factor))
        save(background(), folder / "ic_launcher_background.png", round(108 * factor))
    adaptive = res / "mipmap-anydpi-v26/ic_launcher.xml"
    adaptive.parent.mkdir(parents=True, exist_ok=True)
    adaptive.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@mipmap/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        '    <monochrome android:drawable="@mipmap/ic_launcher_foreground" />\n'
        "</adaptive-icon>\n",
        newline="\n",
    )


if __name__ == "__main__":
    main()
