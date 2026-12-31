"""Draws the Vesper Player launcher icon.

Calm and bright: a soft warm daylight field, a muted slate play mark, a thin
crescent and one small evening star. No glow, no glass, no clutter. The mark
reads at 48 px.

Run: python3 assets/icon/make_icon.py   (needs Pillow)
"""

import math
import os

from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
SS = 2  # supersampling

# Calm day palette.
SKY_TOP = (255, 250, 242)
SKY_BOTTOM = (255, 226, 200)
SUN_HINT = (255, 233, 203)
INK = (58, 72, 102)          # muted slate for the mark
INK_DEEP = (47, 59, 86)
STAR = (228, 163, 100)       # soft amber
BG_FLAT = "#fdf5ec"


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def background(w):
    img = Image.new("RGB", (w, w))
    px = img.load()
    for y in range(w):
        t = y / (w - 1)
        colour = lerp(SKY_TOP, SKY_BOTTOM, t ** 0.9)
        for x in range(w):
            px[x, y] = colour
    # A wide, very soft warm patch high on the field. It suggests daylight
    # without becoming a visible sun.
    glow = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse(
        [-w * 0.15, w * 0.55, w * 1.15, w * 1.35],
        fill=SUN_HINT + (110,),
    )
    glow = glow.filter(ImageFilter.GaussianBlur(w * 0.12))
    return Image.alpha_composite(img.convert("RGBA"), glow)


def rounded_triangle(size, pts, radius):
    """A triangle whose corners are arcs of [radius], on the same edges."""
    n = len(pts)
    path = []
    for i in range(n):
        v = pts[i]
        a = pts[(i - 1) % n]
        b = pts[(i + 1) % n]

        def unit(p, q):
            dx, dy = q[0] - p[0], q[1] - p[1]
            length = math.hypot(dx, dy)
            return dx / length, dy / length

        u1 = unit(v, a)
        u2 = unit(v, b)
        cos = max(-1.0, min(1.0, u1[0] * u2[0] + u1[1] * u2[1]))
        half = math.acos(cos) / 2
        along = radius / math.tan(half)
        t1 = (v[0] + u1[0] * along, v[1] + u1[1] * along)
        t2 = (v[0] + u2[0] * along, v[1] + u2[1] * along)
        bx, by = u1[0] + u2[0], u1[1] + u2[1]
        blen = math.hypot(bx, by)
        bx, by = bx / blen, by / blen
        dist = radius / math.sin(half)
        c = (v[0] + bx * dist, v[1] + by * dist)

        start = math.atan2(t1[1] - c[1], t1[0] - c[0])
        end = math.atan2(t2[1] - c[1], t2[0] - c[0])
        delta = end - start
        while delta > math.pi:
            delta -= 2 * math.pi
        while delta < -math.pi:
            delta += 2 * math.pi
        for step in range(15):
            angle = start + delta * step / 14
            path.append((c[0] + radius * math.cos(angle),
                         c[1] + radius * math.sin(angle)))

    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).polygon(path, fill=255)
    return mask


def crescent(size, outer, inner):
    """A thin crescent: one disc with a second disc taken out of it."""
    mask = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(mask)
    d.ellipse(outer, fill=255)
    d.ellipse(inner, fill=0)
    return mask


def star(size, cx, cy, long_r, short_r):
    mask = Image.new("L", (size, size), 0)
    points = []
    for i in range(8):
        angle = math.radians(i * 45 - 90)
        r = long_r if i % 2 == 0 else short_r
        points.append((cx + r * math.cos(angle), cy + r * math.sin(angle)))
    ImageDraw.Draw(mask).polygon(points, fill=255)
    return mask


def mark(size, with_star=True):
    """The mark alone on transparent: crescent, play triangle, one star."""
    w = size
    s = w / 1024.0

    layer = Image.new("L", (w, w), 0)
    # Crescent, behind and to the left of the triangle.
    layer.paste(
        crescent(
            w,
            (s * 196, s * 300, s * 700, s * 804),
            (s * 300, s * 258, s * 774, s * 742),
        ),
        (0, 0),
    )
    # Play triangle, sitting clear of the crescent.
    play = rounded_triangle(
        w,
        [(s * 470, s * 372), (s * 470, s * 700), (s * 806, s * 536)],
        s * 34,
    )
    layer.paste(255, (0, 0, w, w), play)
    if with_star:
        layer.paste(255, (0, 0, w, w), star(w, s * 742, s * 322, s * 46, s * 13))

    # Ink with a very gentle top-to-bottom shade: calm, not flat.
    grad = Image.new("RGB", (w, w))
    px = grad.load()
    for y in range(w):
        colour = lerp(INK, INK_DEEP, y / (w - 1))
        for x in range(w):
            px[x, y] = colour

    out = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    out.paste(grad, (0, 0))
    out.putalpha(layer)

    # A small amber star sits on top, so the evening hint stays soft.
    if with_star:
        amber = Image.new("RGBA", (w, w), (0, 0, 0, 0))
        amber.paste(Image.new("RGB", (w, w), STAR), (0, 0))
        amber.putalpha(star(w, s * 742, s * 322, s * 46, s * 13))
        out = Image.alpha_composite(out, amber)
    return out


def draw_icon(size=SIZE):
    w = size * SS
    canvas = background(w)
    m = mark(int(w * 0.92))
    layer = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    offset = (w - m.width) // 2
    layer.paste(m, (offset, int(w * 0.04)))
    out = Image.alpha_composite(canvas, layer)
    return out.resize((size, size), Image.LANCZOS)


def foreground(size):
    """The mark alone on transparent, sized for Android's adaptive layer."""
    w = int(size * SS)
    m = mark(int(w * 0.46))
    out = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    out.paste(m, ((w - m.width) // 2, (w - m.height) // 2))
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
            f'    <color name="ic_launcher_background">{BG_FLAT}</color>\n'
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
