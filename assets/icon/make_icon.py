"""Draws the Vesper Player launcher icon.

A deep teal field with a mint-to-blue sun sitting behind four dark
horizontal bars. Reads at 48 px.

Run: python3 assets/icon/make_icon.py   (needs Pillow)
"""

import os

from PIL import Image, ImageDraw

SIZE = 1024
SS = 2  # supersampling

# Palette from the icon SVG.
BG = (6, 46, 63)            # #062E3F
SUN_TOP = (124, 247, 212)   # #7CF7D4
SUN_BOTTOM = (43, 165, 255)  # #2BA5FF
BG_HEX = "#062E3F"

BARS = [(40, 104, 120, 6), (40, 119, 120, 8),
        (40, 136, 120, 10), (40, 155, 120, 14)]


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def _sun_gradient(w, s):
    """Vertical gradient across the sun's bounding box."""
    grad = Image.new("RGB", (w, w))
    gp = grad.load()
    top_y = s * 42
    bot_y = s * 154
    span = bot_y - top_y
    for y in range(w):
        t = (y - top_y) / span
        t = max(0.0, min(1.0, t))
        colour = lerp(SUN_TOP, SUN_BOTTOM, t)
        for x in range(w):
            gp[x, y] = colour
    return grad


def _circle_mask(w, s):
    mask = Image.new("L", (w, w), 0)
    ImageDraw.Draw(mask).ellipse(
        [s * 44, s * 42, s * 156, s * 154], fill=255
    )
    return mask


def draw_icon(size=SIZE):
    w = size * SS
    s = w / 200.0
    img = Image.new("RGB", (w, w), BG)
    grad = _sun_gradient(w, s)
    mask = _circle_mask(w, s)
    img.paste(grad, (0, 0), mask)
    d = ImageDraw.Draw(img)
    for (x, y, ww, hh) in BARS:
        d.rectangle([s * x, s * y, s * (x + ww), s * (y + hh)], fill=BG)
    return img.convert("RGBA").resize((size, size), Image.LANCZOS)


def foreground(size):
    """The mark alone on transparent, sized for Android's adaptive layer."""
    w = int(size * SS)
    s = w / 200.0
    out = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    grad = _sun_gradient(w, s)
    mask = _circle_mask(w, s)
    out.paste(grad, (0, 0), mask)
    d = ImageDraw.Draw(out)
    for (x, y, ww, hh) in BARS:
        d.rectangle([s * x, s * y, s * (x + ww), s * (y + hh)], fill=BG)
    return out.resize((size, size), Image.LANCZOS)


ANDROID = {
    "mdpi": 48,
    "hdpi": 72,
    "xhdpi": 96,
    "xxhdpi": 144,
    "xxxhdpi": 192,
}


def write_android(out_dir, icon):
    root = os.path.join(out_dir, "android")
    fg = foreground(432)
    for name, px in ANDROID.items():
        folder = os.path.join(root, f"mipmap-{name}")
        os.makedirs(folder, exist_ok=True)
        icon.resize((px, px), Image.LANCZOS).save(
            os.path.join(folder, "ic_launcher.png")
        )
        fg.resize((int(px * 2.25), int(px * 2.25)), Image.LANCZOS).save(
            os.path.join(folder, "ic_launcher_foreground.png")
        )
    anydpi = os.path.join(root, "mipmap-anydpi-v26")
    os.makedirs(anydpi, exist_ok=True)
    with open(os.path.join(anydpi, "ic_launcher.xml"), "w") as f:
        f.write(
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
            '    <background android:drawable="@color/ic_launcher_background" />\n'
            '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
            '</adaptive-icon>\n'
        )
    values = os.path.join(root, "values")
    os.makedirs(values, exist_ok=True)
    with open(os.path.join(values, "colors.xml"), "w") as f:
        f.write(
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<resources>\n'
            f'    <color name="ic_launcher_background">{BG_HEX}</color>\n'
            '</resources>\n'
        )


if __name__ == "__main__":
    out_dir = os.path.dirname(os.path.abspath(__file__))
    icon = draw_icon(1024)
    icon.save(os.path.join(out_dir, "vesper_icon.png"))
    icon.resize((512, 512), Image.LANCZOS).save(
        os.path.join(out_dir, "vesper_icon_512.png")
    )
    write_android(out_dir, icon)

    sheet = Image.new("RGB", (1024, 360), (24, 24, 28))
    tile = icon.resize((240, 240), Image.LANCZOS)
    circle = Image.new("L", (240, 240), 0)
    ImageDraw.Draw(circle).ellipse([0, 0, 239, 239], fill=255)
    sheet.paste(tile, (60, 60), circle)
    squircle = Image.new("L", (240, 240), 0)
    ImageDraw.Draw(squircle).rounded_rectangle(
        [0, 0, 239, 239], radius=54, fill=255
    )
    sheet.paste(tile, (350, 60), squircle)
    x = 700
    for px in (128, 96, 64, 48):
        small = icon.resize((px, px), Image.LANCZOS)
        sheet.paste(small, (x, 60 + (240 - px) // 2))
        x += px + 24
    sheet.save(os.path.join(out_dir, "vesper_icon_preview.png"))
    print("wrote icon, preview and android launcher assets")
