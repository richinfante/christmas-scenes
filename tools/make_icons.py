#!/usr/bin/env python3
"""Builds the app icons from rendered stills of a scene.

    # 1. render stills (no pan/zoom; full / fire-only / no-fire at several moments)
    THEVIBE_ICON=build/icon "build/dd/Build/Products/Debug/Christmas Scenes.app/Contents/MacOS/Christmas Scenes"
    # 2. build the asset catalog from one of those moments
    python3 tools/make_icons.py build/icon --frame 5

Writes TheVibe/Assets.xcassets with:
  AppIcon.appiconset                   iPhone/iPad (1024, system-masked) and Mac (rounded square, all sizes)
  App Icon & Top Shelf Image.brandassets
    App Icon.imagestack                tvOS 400x240 @1x/@2x, two parallax layers: fire-lit hearth (back),
    App Icon - App Store.imagestack    flames (front, transparent); App Store 1280x768
    Top Shelf Image(.Wide).imageset    1920x720 / 2320x720 @1x/@2x
"""
import argparse
import json
import os

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "TheVibe", "Assets.xcassets")
INFO = {"author": "xcode", "version": 1}

# Crops in normalized plate coordinates: (center x, center y, width as fraction of plate width).
ICON_CROP = (0.503, 0.70, 0.16)      # square, close on the flames and log
TV_CROP = (0.503, 0.69, 0.23)        # 5:3
TOP_SHELF_Y = 0.6                    # full-width 8:3 / 2320:720 bands centered here


def crop(img, cx, cy, width_frac, aspect):
    W, H = img.size
    w = width_frac * W
    h = w / aspect
    box = (round(cx * W - w / 2), round(cy * H - h / 2), round(cx * W + w / 2), round(cy * H + h / 2))
    return img.crop(box)


def band(img, aspect, cy):
    W, H = img.size
    h = W / aspect
    top = min(max(cy * H - h / 2, 0), H - h)
    return img.crop((0, round(top), W, round(top + h)))


def grade(img):
    """A touch more contrast and warmth, plus a soft vignette, so it reads at small sizes."""
    img = ImageEnhance.Contrast(img).enhance(1.12)
    img = ImageEnhance.Color(img).enhance(1.08)
    w, h = img.size
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    r = np.hypot((x / w - 0.5) / 0.62, (y / h - 0.5) / 0.62)
    v = np.clip(1.0 - 0.45 * np.clip(r - 0.45, 0, 1) ** 1.4, 0, 1)
    a = np.asarray(img).astype(np.float32) * v[..., None]
    return Image.fromarray(np.clip(a, 0, 255).astype(np.uint8))


def fire_to_alpha(img):
    """Fire rendered on black -> transparent PNG (alpha from brightness, colour un-premultiplied)."""
    a = np.asarray(img.convert("RGB")).astype(np.float32) / 255
    alpha = np.clip(a.max(axis=2) * 1.15, 0, 1)
    rgb = np.where(alpha[..., None] > 1e-3, a / np.maximum(alpha[..., None], 1e-3), 0)
    out = np.dstack([np.clip(rgb, 0, 1), alpha])
    return Image.fromarray((out * 255).astype(np.uint8), "RGBA")


def mac_icon(square, size):
    """macOS doesn't mask icons: draw the rounded square (824/1024 with ~185 radius) and a shadow."""
    S = 1024
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    inset, body = 100, 824
    mask = Image.new("L", (body, body), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, body - 1, body - 1), radius=185, fill=255)
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow.paste((0, 0, 0, 110), (inset, inset + 12), mask)
    shadow = shadow.filter(ImageFilter.GaussianBlur(14))
    canvas = Image.alpha_composite(canvas, shadow)
    art = square.resize((body, body), Image.LANCZOS).convert("RGBA")
    art.putalpha(mask)
    canvas.alpha_composite(art, (inset, inset))
    return canvas.resize((size, size), Image.LANCZOS)


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)


def save(img, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path, optimize=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("frames", help="directory of rendered stills")
    ap.add_argument("--scene", default="yule-hearth")
    ap.add_argument("--frame", type=int, default=5)
    a = ap.parse_args()
    pre = os.path.join(a.frames, f"{a.scene}-{a.frame}-")
    full = Image.open(pre + "full.png").convert("RGB")
    fire = Image.open(pre + "fire.png").convert("RGB")
    plate = Image.open(pre + "plate.png").convert("RGB")

    write_json(os.path.join(ASSETS, "Contents.json"), {"info": INFO})

    # iPhone / iPad / Mac
    square = grade(crop(full, *ICON_CROP, aspect=1))
    icon_dir = os.path.join(ASSETS, "AppIcon.appiconset")
    save(square.resize((1024, 1024), Image.LANCZOS), os.path.join(icon_dir, "icon-1024.png"))
    images = [{"filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}]
    for pt in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = pt * scale
            name = f"mac-{pt}@{scale}x.png"
            save(mac_icon(square, px), os.path.join(icon_dir, name))
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{pt}x{pt}"})
    write_json(os.path.join(icon_dir, "Contents.json"), {"images": images, "info": INFO})

    # tvOS layered icon: back = hearth without the fire (still fire-lit), front = the flames.
    brand = os.path.join(ASSETS, "App Icon & Top Shelf Image.brandassets")
    back_src = grade(crop(plate, *TV_CROP, aspect=5 / 3))
    front_src = fire_to_alpha(crop(fire, *TV_CROP, aspect=5 / 3))

    def stack(name, sizes):
        sdir = os.path.join(brand, f"{name}.imagestack")
        layers = []
        for layer, src in (("Front", front_src), ("Back", back_src)):
            ldir = os.path.join(sdir, f"{layer}.imagestacklayer")
            imgs = []
            for scale, (w, h) in sizes:
                fname = f"{layer.lower()}{'' if scale == 1 else f'@{scale}x'}.png"
                out = src.resize((w, h), Image.LANCZOS)
                save(out if layer == "Front" else out.convert("RGB"), os.path.join(ldir, "Content.imageset", fname))
                imgs.append({"filename": fname, "idiom": "tv", "scale": f"{scale}x"})
            write_json(os.path.join(ldir, "Content.imageset", "Contents.json"), {"images": imgs, "info": INFO})
            write_json(os.path.join(ldir, "Contents.json"), {"info": INFO})
            layers.append({"filename": f"{layer}.imagestacklayer"})
        write_json(os.path.join(sdir, "Contents.json"), {"info": INFO, "layers": layers})

    stack("App Icon", [(1, (400, 240)), (2, (800, 480))])
    stack("App Icon - App Store", [(1, (1280, 768))])

    def top_shelf(name, w, h):
        sdir = os.path.join(brand, f"{name}.imageset")
        art = grade(band(full, w / h, TOP_SHELF_Y))
        imgs = []
        for scale in (1, 2):
            fname = f"top-shelf{'' if scale == 1 else '@2x'}.png"
            save(art.resize((w * scale, h * scale), Image.LANCZOS), os.path.join(sdir, fname))
            imgs.append({"filename": fname, "idiom": "tv", "scale": f"{scale}x"})
        write_json(os.path.join(sdir, "Contents.json"), {"images": imgs, "info": INFO})

    top_shelf("Top Shelf Image", 1920, 720)
    top_shelf("Top Shelf Image Wide", 2320, 720)

    write_json(os.path.join(brand, "Contents.json"), {"assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ], "info": INFO})

    # Previews for review
    prev = os.path.join(a.frames, "preview")
    os.makedirs(prev, exist_ok=True)
    square.resize((512, 512), Image.LANCZOS).save(os.path.join(prev, "ios.png"))
    mac_icon(square, 512).save(os.path.join(prev, "mac.png"))
    tv = back_src.resize((800, 480), Image.LANCZOS).convert("RGBA")
    tv.alpha_composite(front_src.resize((800, 480), Image.LANCZOS))
    tv.save(os.path.join(prev, "tv.png"))
    front_src.resize((800, 480), Image.LANCZOS).save(os.path.join(prev, "tv-front.png"))
    back_src.resize((800, 480), Image.LANCZOS).save(os.path.join(prev, "tv-back.png"))
    grade(band(full, 1920 / 720, TOP_SHELF_Y)).resize((1200, 450), Image.LANCZOS).save(os.path.join(prev, "top-shelf.png"))
    print("wrote", ASSETS)


if __name__ == "__main__":
    main()
