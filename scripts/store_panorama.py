#!/usr/bin/env python3
"""App Store panorama: one wide canvas of framed app screens, sliced into store shots.

    scripts/store_panorama.py <raw-captures-dir> <out-dir> [--plan plan.json]

Each slot of the plan is one 1320 x 2868 store shot: a short headline over a warm brand
background, the real app screen in a tilted phone. The background, a few extra phones and
round food photos cross the edges between neighbouring shots, so the row reads as one
picture when swiped. Writes 01-<name>.png ... (RGB, no alpha), panorama.png (half size) and
manifest.json.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import sys

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

W, H = 1320, 2868

# DinnerOS brand colours (website/assets/site.css).
PALETTE = {
    "saffron": (242, 182, 61),
    "tomato": (228, 87, 61),
    "plum": (123, 79, 166),
    "green": (31, 92, 54),
    "green_deep": (23, 74, 43),
    "leaf": (143, 198, 90),
    "plate": (247, 243, 232),
    "sky": (58, 134, 200),
}

DEFAULT_PLAN = {
    "slots": [
        {"name": "menu", "headline": "Dinner, planned in a tap", "shot": "s111-menu", "color": "saffron"},
        {"name": "search", "headline": "Find it, even with typos", "shot": "s111-search", "color": "tomato"},
        {"name": "pick", "headline": "Use what you already have", "shot": "s111-pick", "color": "leaf"},
        {"name": "buy-or-make", "headline": "Buy the sauce, skip the work", "shot": "s111-buymake",
         "color": "plum"},
        {"name": "shop", "headline": "One list for the whole week", "shot": "s111-shop", "color": "tomato"},
        {"name": "pantry", "headline": "Know what's in your pantry", "shot": "s111-pantry", "color": "green"},
        {"name": "shared", "headline": "Recipes from other cooks", "shot": "s111-shared", "color": "saffron"},
        {"name": "cook", "headline": "Cook along, step by step", "shot": "s111-06-cook-steps-timer",
         "color": "plum"},
    ],
    # Phones behind a slot's own phone that cross into the next slot: (slot index, shot, side).
    "extras": [],
    # Round food photos on the seams: {"shot", "box": [x0, y0, x1, y1] in the capture, "seam", "y", "d"}.
    "plates": [],
}


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def luminance(c):
    def ch(v):
        v /= 255
        return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4

    r, g, b = (ch(v) for v in c)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def text_color(bg):
    """White or deep green, whichever contrasts more with the background."""
    white, deep = (255, 255, 255), (16, 48, 29)
    lb = luminance(bg)

    def contrast(c):
        lc = luminance(c)
        hi, lo = max(lb, lc), min(lb, lc)
        return (hi + 0.05) / (lo + 0.05)

    return white if contrast(white) >= contrast(deep) else deep


def font(size):
    for path, variation in (
        ("/System/Library/Fonts/SFNS.ttf", "Bold"),
        ("/System/Library/Fonts/Avenir Next.ttc", None),
        ("/System/Library/Fonts/Helvetica.ttc", None),
    ):
        if not os.path.exists(path):
            continue
        try:
            f = ImageFont.truetype(path, size, index=1 if path.endswith("Helvetica.ttc") else 0)
            if variation:
                try:
                    f.set_variation_by_name(variation)
                except Exception:
                    pass
            return f
        except OSError:
            continue
    return ImageFont.load_default()


def background(n, colors):
    """A horizontal gradient through each slot's colour, with soft bands and circles across seams."""
    width = W * n
    stops = [PALETTE[c] for c in colors]
    strip = Image.new("RGB", (width, 1))
    for x in range(width):
        pos = x / W - 0.5  # slot centres sit on the stops
        i = max(0, min(n - 1, int(math.floor(pos))))
        t = min(1.0, max(0.0, pos - i))
        # Hold each colour across the middle of its slot, blend near the seam.
        t = 0.0 if t < 0.35 else 1.0 if t > 0.65 else (t - 0.35) / 0.3
        t = t * t * (3 - 2 * t)
        strip.putpixel((x, 0), lerp(stops[i], stops[min(i + 1, n - 1)], t))
    bg = strip.resize((width, H), Image.NEAREST)
    shade = Image.new("L", (1, H))
    for y in range(H):
        shade.putpixel((0, y), int(255 * (1.0 - 0.10 * y / H)))
    bg = ImageChops.multiply(bg, shade.resize((width, H)).convert("RGB"))

    overlay = Image.new("RGBA", (width, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(overlay)
    # One cream ribbon waving through the whole row.
    points = []
    for x in range(0, width + 40, 40):
        y = H * 0.74 + math.sin(x / W * math.pi * 0.9) * 260
        points.append((x, y))
    for k, alpha in ((0, 46), (90, 30)):
        poly = [(x, y + k) for x, y in points] + [(width, H), (0, H)]
        d.polygon(poly, fill=(*PALETTE["plate"], alpha))
    # Big soft circles centred on every seam.
    for s in range(1, n):
        cx = s * W
        r = 520 + (s % 3) * 90
        cy = 1250 + ((s * 397) % 700)
        d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=(255, 255, 255, 30))
        r2 = 210
        cy2 = 420 + ((s * 211) % 300)
        d.ellipse((cx - r2 + 140, cy2 - r2, cx + r2 + 140, cy2 + r2), fill=(255, 255, 255, 22))
    overlay = overlay.filter(ImageFilter.GaussianBlur(6))
    return Image.alpha_composite(bg.convert("RGBA"), overlay)


def rounded_mask(size, radius):
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius=radius, fill=255)
    return m


def phone(screen, height):
    """The capture inside a phone: dark bezel, rounded screen, a Dynamic Island."""
    sh = height - 2 * int(height * 0.0125)
    sw = int(screen.width * sh / screen.height)
    bezel = int(height * 0.0125)
    pw, ph = sw + 2 * bezel, sh + 2 * bezel
    body = Image.new("RGBA", (pw, ph), (0, 0, 0, 0))
    d = ImageDraw.Draw(body)
    outer_r = int(pw * 0.15)
    d.rounded_rectangle((0, 0, pw - 1, ph - 1), radius=outer_r, fill=(22, 24, 23, 255))
    d.rounded_rectangle((2, 2, pw - 3, ph - 3), radius=outer_r - 2, outline=(90, 94, 92, 255), width=3)
    shot = screen.convert("RGB").resize((sw, sh), Image.LANCZOS)
    body.paste(shot, (bezel, bezel), rounded_mask((sw, sh), outer_r - bezel))
    iw, ih = int(sw * 0.29), int(sw * 0.085)
    ix, iy = (pw - iw) // 2, bezel + int(sh * 0.012)
    d.rounded_rectangle((ix, iy, ix + iw, iy + ih), radius=ih // 2, fill=(0, 0, 0, 255))
    return body


def place(canvas, layer, cx, cy, angle, shadow=True):
    rotated = layer.rotate(angle, resample=Image.BICUBIC, expand=True)
    x, y = int(cx - rotated.width / 2), int(cy - rotated.height / 2)
    if shadow:
        alpha = rotated.getchannel("A")
        sh = Image.new("RGBA", rotated.size, (10, 20, 12, 0))
        sh.putalpha(alpha.point(lambda v: int(v * 0.45)))
        pad = 120
        big = Image.new("RGBA", (rotated.width + 2 * pad, rotated.height + 2 * pad), (0, 0, 0, 0))
        big.paste(sh, (pad, pad))
        big = big.filter(ImageFilter.GaussianBlur(38))
        canvas.alpha_composite(big, (x - pad + 18, y - pad + 40)) if x - pad + 18 >= 0 and y - pad + 40 >= 0 else \
            paste_clipped(canvas, big, x - pad + 18, y - pad + 40)
    paste_clipped(canvas, rotated, x, y)


def paste_clipped(canvas, layer, x, y):
    """alpha_composite that allows the layer to hang off the canvas."""
    x0, y0 = max(0, x), max(0, y)
    x1, y1 = min(canvas.width, x + layer.width), min(canvas.height, y + layer.height)
    if x1 <= x0 or y1 <= y0:
        return
    crop = layer.crop((x0 - x, y0 - y, x1 - x, y1 - y))
    canvas.alpha_composite(crop, (x0, y0))


def plate(photo, d):
    """A round food photo on a cream rim."""
    side = min(photo.size)
    left, top = (photo.width - side) // 2, (photo.height - side) // 2
    img = photo.convert("RGB").crop((left, top, left + side, top + side)).resize((d, d), Image.LANCZOS)
    rim = int(d * 0.06)
    out = Image.new("RGBA", (d + 2 * rim, d + 2 * rim), (0, 0, 0, 0))
    ImageDraw.Draw(out).ellipse((0, 0, out.width - 1, out.height - 1), fill=(*PALETTE["plate"], 255))
    m = Image.new("L", (d, d), 0)
    ImageDraw.Draw(m).ellipse((0, 0, d - 1, d - 1), fill=255)
    out.paste(img, (rim, rim), m)
    return out


def wrap(draw, text, f, max_width):
    words, lines, line = text.split(), [], ""
    for w in words:
        trial = (line + " " + w).strip()
        if draw.textlength(trial, font=f) <= max_width or not line:
            line = trial
        else:
            lines.append(line)
            line = w
    if line:
        lines.append(line)
    return lines


def headline(canvas, slot_index, text, bg):
    d = ImageDraw.Draw(canvas)
    size = 132
    f = font(size)
    while size > 80:
        f = font(size)
        lines = wrap(d, text, f, W - 220)
        if len(lines) <= 2:
            break
        size -= 6
    lines = wrap(d, text, f, W - 220)
    color = text_color(bg)
    y = 230
    for line in lines:
        tw = d.textlength(line, font=f)
        x = slot_index * W + (W - tw) / 2
        d.text((x, y), line, font=f, fill=color)
        y += int(size * 1.12)
    return y


def load(raw, name):
    for ext in (".png", ".jpg", ".jpeg"):
        p = os.path.join(raw, name + ext)
        if os.path.exists(p):
            return Image.open(p)
    raise FileNotFoundError(f"No capture named {name} in {raw}")


def compose(raw, out, plan):
    slots = plan["slots"]
    n = len(slots)
    canvas = background(n, [s["color"] for s in slots])
    width = W * n
    phone_h = 2080
    tops = []
    for i, s in enumerate(slots):
        bg = canvas.getpixel((i * W + W // 2, 300))[:3]
        tops.append(headline(canvas, i, s["headline"], bg))

    # Plates go first, so phones sit over them.
    for p in plan.get("plates", []):
        photo = load(raw, p["shot"]).crop(tuple(p["box"]))
        layer = plate(photo, p.get("d", 420))
        place(canvas, layer, p["seam"] * W + p.get("dx", 0), p["y"], p.get("angle", 0))

    for e in plan.get("extras", []):
        i = e["slot"]
        side = 1 if e.get("side", "right") == "right" else -1
        layer = phone(load(raw, e["shot"]), int(phone_h * 0.9))
        cx = i * W + W / 2 + side * (W * 0.52)
        place(canvas, layer, cx, H - 1010 + e.get("dy", 0), side * 9)

    for i, s in enumerate(slots):
        layer = phone(load(raw, s["shot"]), phone_h)
        angle = s.get("angle", -4 if i % 2 == 0 else 4)
        cx = i * W + W / 2 + s.get("dx", 0)
        cy = max(tops[i] + 70, 560) + phone_h / 2 + s.get("dy", 0)
        place(canvas, layer, cx, cy, angle)

    os.makedirs(out, exist_ok=True)
    rgb = canvas.convert("RGB")
    manifest = []
    for i, s in enumerate(slots):
        name = f"{i + 1:02d}-{s['name']}.png"
        rgb.crop((i * W, 0, (i + 1) * W, H)).save(os.path.join(out, name), optimize=True)
        manifest.append({"file": name, "headline": s["headline"], "screen": s["shot"]})
    rgb.resize((width // 2, H // 2), Image.LANCZOS).save(os.path.join(out, "panorama.png"), optimize=True)
    with open(os.path.join(out, "manifest.json"), "w") as fh:
        json.dump({"size": [W, H], "shots": manifest, "panorama": "panorama.png"}, fh, indent=2)
    return manifest


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("raw")
    ap.add_argument("out")
    ap.add_argument("--plan")
    a = ap.parse_args(argv)
    plan = DEFAULT_PLAN
    if a.plan:
        with open(a.plan) as fh:
            plan = json.load(fh)
    for m in compose(a.raw, a.out, plan):
        print(m["file"], "-", m["headline"])


if __name__ == "__main__":
    main(sys.argv[1:])
