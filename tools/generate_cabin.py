#!/usr/bin/env python3
"""Procedural stand-in for an AI-generated cabin plate.

Writes, into --out:
  plate.jpg         over-generated background (default 4416x2484 = 1.15x 4K)
  thumb.jpg         gallery thumbnail
  mask_fire.png     alpha = firebox opening (flames are clipped to this)
  mask_window.png   alpha = window glass (snowfall is clipped to this)
  light_fire.png    alpha = how much firelight each pixel picks up (flicker)
  scene.json        layer manifest, all coords normalized to the plate (0..1, top-left)

A real AI plate replaces plate.jpg; the masks and manifest keep the same format.
"""
import argparse
import json
import math
import os

import numpy as np
from PIL import Image
from scipy import ndimage
from scipy.spatial import cKDTree

OVERSCAN = 1.15

VARIANTS = {
    "fireside": dict(
        id="cabin-fireside", title="Fireside", subtitle="Moonlit pines, a crackling hearth",
        seed=7, moon=True, fog=0.0, snow_density=0.7, wind=0.15, fire=1.0, music=["christmas"],
    ),
    "blizzard": dict(
        id="cabin-blizzard", title="Blizzard", subtitle="Whiteout beyond the glass",
        seed=21, moon=False, fog=0.75, snow_density=2.2, wind=0.9, fire=0.85, music=["christmas"],
    ),
}


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def noise(rng, shape, cell_y, cell_x=None):
    """Smooth value noise in [0,1] with the given feature size in pixels."""
    cell_x = cell_y if cell_x is None else cell_x
    h, w = shape
    cy, cx = max(cell_y, 1.0), max(cell_x, 1.0)
    small = rng.random((int(h / cy) + 4, int(w / cx) + 4)).astype(np.float32)
    up = ndimage.zoom(small, (cy, cx), order=3, prefilter=False)
    return np.clip(up[:h, :w], 0, 1)


def fbm(rng, shape, cell, octaves=4, aniso=1.0):
    out = np.zeros(shape, np.float32)
    amp, total = 1.0, 0.0
    for _ in range(octaves):
        out += amp * noise(rng, shape, cell, cell * aniso)
        total += amp
        amp *= 0.5
        cell /= 2.0
        if cell < 1.5:
            break
    return out / total


def rgb(*c):
    return np.array(c, np.float32)


def capsule_dist(X, Y, ax, ay, bx, by):
    px, py = X - ax, Y - ay
    vx, vy = bx - ax, by - ay
    t = np.clip((px * vx + py * vy) / (vx * vx + vy * vy), 0, 1)
    return np.hypot(px - t * vx, py - t * vy), t


def render(v, W):
    H = round(W * 9 / 16)
    s = W / 4416.0  # feature scale so previews look like the full render
    rng = np.random.default_rng(v["seed"])
    Y, X = np.mgrid[0:H, 0:W].astype(np.float32)
    shape = (H, W)

    albedo = np.zeros((H, W, 3), np.float32)
    emissive = np.zeros((H, W, 3), np.float32)

    FLOOR = 0.80 * H
    CH0, CH1 = 0.355 * W, 0.645 * W
    MAN = (0.335 * W, 0.665 * W, 0.425 * H, 0.468 * H)
    FB = (0.418 * W, 0.582 * W, 0.535 * H, 0.588 * H, 0.785 * H)  # x0,x1,arch top,arch springline,bottom
    HEARTH = (0.33 * W, 0.67 * W, 0.785 * H, 0.83 * H)
    WINDOWS = [(0.075 * W, 0.262 * W, 0.19 * H, 0.63 * H), (0.738 * W, 0.925 * W, 0.19 * H, 0.63 * H)]

    # ---------------------------------------------------------------- log wall
    lh = 0.072 * H
    row = np.floor(Y / lh).astype(np.int32)
    t = Y / lh - row
    rows = row.max() + 2
    tone = (0.75 + 0.45 * rng.random(rows)).astype(np.float32)[row]
    grain = 0.6 * noise(rng, shape, 5 * s, 220 * s) + 0.4 * noise(rng, shape, 1.6 * s, 70 * s)
    cyl = np.maximum(np.sin(np.pi * np.clip(t, 0, 1)), 0) ** 0.45
    wood = rgb(0.43, 0.26, 0.135)
    wall = wood * (tone * (0.7 + 0.6 * grain) * (0.35 + 0.65 * cyl))[..., None]
    chink = np.maximum(smoothstep(0.075, 0.035, t), smoothstep(0.925, 0.965, t))
    chink_col = rgb(0.42, 0.37, 0.3) * (0.7 + 0.3 * noise(rng, shape, 3 * s))[..., None]
    wall = wall * (1 - chink[..., None]) + chink_col * chink[..., None]
    # knots
    for _ in range(int(60)):
        kx, ky = rng.random() * W, (np.floor(rng.random() * rows) + 0.5) * lh
        kr = (8 + 14 * rng.random()) * s
        d = np.hypot((X - kx) / 2.2, Y - ky) / kr
        wall *= (1 - 0.55 * smoothstep(1.0, 0.3, d))[..., None]
    albedo[:] = wall

    # ------------------------------------------------------------------- floor
    vx, vy = 0.5 * W, 0.42 * H
    fl = Y > FLOOR
    d = np.maximum(Y - vy, 1.0)
    u = (X - vx) / d
    pw = 0.11
    idx = np.floor(u / pw).astype(np.int32)
    fu = u / pw - idx
    ptone = (0.7 + 0.5 * rng.random(400)).astype(np.float32)[(idx + 200) % 400]
    depth = 600.0 * s / d
    seg = np.floor(depth * 3.0 + ptone * 7.0)
    seg_gap = np.abs(depth * 3.0 + ptone * 7.0 - seg - 0.5) > 0.49
    pgrain = 0.5 + 0.5 * np.sin(u * 900 + 6 * noise(rng, shape, 30 * s))
    plank = rgb(0.34, 0.2, 0.1) * (ptone * (0.75 + 0.25 * pgrain))[..., None]
    gap = (fu < 0.04) | (fu > 0.985) | seg_gap
    plank[gap] *= 0.25
    albedo[fl] = plank[fl]
    # rug
    ru = (X - 0.5 * W) / (0.24 * W)
    rv = (Y - 0.895 * H) / (0.07 * H)
    rr = np.hypot(ru, rv)
    rug = (rr < 1.0) & fl
    band = np.cos(rr * 46.0 + 2.5 * noise(rng, shape, 40 * s)) * 0.5 + 0.5
    rug_col = rgb(0.3, 0.07, 0.05) * (1 - band)[..., None] + rgb(0.26, 0.15, 0.08) * band[..., None]
    rug_col = np.where((band > 0.93)[..., None], rgb(0.45, 0.38, 0.26), rug_col)
    rug_col *= (0.8 + 0.2 * noise(rng, shape, 2 * s))[..., None]
    edge = smoothstep(1.0, 0.97, rr)
    albedo[rug] = (rug_col * edge[..., None] + albedo * (1 - edge[..., None]))[rug]

    # ------------------------------------------------------- stone chimney breast
    x0i, x1i = int(CH0), int(CH1)
    ch_h = int(HEARTH[2])
    sub = (slice(0, ch_h), slice(x0i, x1i))
    sh, sw = ch_h, x1i - x0i
    sx, sy = 0.034 * W, 0.044 * H
    seeds = []
    for j in range(int(sh / sy) + 2):
        off = (j % 2) * 0.5
        for i in range(int(sw / sx) + 2):
            seeds.append(((i + off + rng.uniform(-0.3, 0.3)) * sx, (j + rng.uniform(-0.25, 0.25)) * sy))
    seeds = np.array(seeds, np.float32)
    aniso = np.array([1.0, 1.45], np.float32)
    tree = cKDTree(seeds * aniso)
    sY, sX = np.mgrid[0:sh, 0:sw].astype(np.float32)
    pts = np.stack([sX.ravel(), sY.ravel()], 1) * aniso
    dist, nn = tree.query(pts, k=2, workers=-1)
    edge_d = (dist[:, 1] - dist[:, 0]).reshape(sh, sw)
    owner = nn[:, 0].reshape(sh, sw)
    n = len(seeds)
    pal = np.array([[0.46, 0.44, 0.41], [0.52, 0.47, 0.4], [0.38, 0.36, 0.35], [0.5, 0.42, 0.34], [0.43, 0.41, 0.38]], np.float32)
    stone_col = pal[rng.integers(0, len(pal), n)] * (0.75 + 0.4 * rng.random((n, 1))).astype(np.float32)
    mortar_w = 4.5 * s
    bump = smoothstep(mortar_w, mortar_w + 22 * s, edge_d)
    tex = fbm(rng, (sh, sw), 18 * s, 4)
    stone = stone_col[owner] * ((0.45 + 0.55 * bump ** 0.6) * (0.75 + 0.45 * tex))[..., None]
    mortar = smoothstep(mortar_w + 1.5 * s, mortar_w - 1.0 * s, edge_d)
    stone = stone * (1 - mortar[..., None]) + rgb(0.2, 0.18, 0.16) * mortar[..., None]
    albedo[sub] = stone
    # contact shadow of the breast onto the wall
    side = np.minimum(np.abs(X - CH0), np.abs(X - CH1))
    outside_ch = (X < CH0) | (X > CH1)
    albedo *= (1 - 0.55 * np.exp(-side / (40 * s)) * outside_ch * (Y < FLOOR))[..., None]

    # ------------------------------------------------------------- hearth slab
    hx0, hx1, hy0, hy1 = HEARTH
    hm = (X > hx0) & (X < hx1) & (Y > hy0) & (Y < hy1)
    slab = rgb(0.5, 0.47, 0.43) * (0.8 + 0.3 * fbm(rng, shape, 25 * s, 3))[..., None]
    slab *= (1 - 0.4 * smoothstep(hy0 + 0.012 * H, hy1, Y))[..., None]  # front face darker
    lip = (Y < hy0 + 0.006 * H)
    slab[lip] *= 1.25
    albedo[hm] = slab[hm]

    # ------------------------------------------------------------------ firebox
    fx0, fx1, fat, fas, fby = FB
    fcx, fhw = (fx0 + fx1) / 2, (fx1 - fx0) / 2
    arch_y = fat + (fas - fat) * ((X - fcx) / fhw) ** 2
    fire_mask = (X > fx0) & (X < fx1) & (Y > arch_y) & (Y < fby)
    # soot on the stones around the opening
    soot = np.exp(-np.maximum(arch_y - Y, 0) / (60 * s)) * (np.abs(X - fcx) < fhw * 1.15) * (Y < fby)
    albedo *= (1 - 0.6 * soot * ~fire_mask)[..., None]
    # inside: back wall inset with dark side planes
    inset = 0.2 * fhw
    back = (np.abs(X - fcx) < fhw - inset) & (Y < fby - 0.03 * H)
    brick_row = np.floor((Y - fat) / (14 * s))
    brick = ((np.abs(((X + (brick_row % 2) * 20 * s) / (40 * s)) % 1 - 0.5) > 0.46) | ((((Y - fat) / (14 * s)) % 1) > 0.88))
    inner = np.where(back[..., None], rgb(0.16, 0.07, 0.045), rgb(0.07, 0.035, 0.025))
    inner = inner * np.where(brick, 0.45, 1.0)[..., None] * (0.7 + 0.5 * noise(rng, shape, 8 * s))[..., None]
    albedo[fire_mask] = inner[fire_mask]
    # ember bed + logs
    ember_n = fbm(rng, shape, 10 * s, 3)
    bed = fire_mask & (Y > fby - 0.035 * H)
    bed_glow = smoothstep(0.35, 0.8, ember_n) * smoothstep(fby - 0.035 * H, fby - 0.01 * H, Y)
    emissive += (bed_glow * bed)[..., None] * rgb(2.6, 0.75, 0.15)
    albedo[bed] = rgb(0.12, 0.1, 0.09)
    logs = [(-0.75, 0.02, 0.6, 0.019), (0.75, 0.024, 0.6, 0.018), (0.0, 0.055, 0.8, 0.021)]
    for (ox, oy, ln, rad) in logs:
        cy = fby - oy * H - 0.012 * H
        ang = -0.2 if ox < 0 else (0.2 if ox > 0 else 0.0)
        cx = fcx + ox * fhw * 0.45
        hl = ln * fhw
        ax_, ay_ = cx - hl * math.cos(ang), cy - hl * math.sin(ang)
        bx_, by_ = cx + hl * math.cos(ang), cy + hl * math.sin(ang)
        dd, tt = capsule_dist(X, Y, ax_, ay_, bx_, by_)
        r = rad * H
        m = dd < r
        bark = 0.6 + 0.4 * noise(rng, shape, 3 * s, 18 * s)
        albedo[m] = (rgb(0.09, 0.055, 0.035) * bark[..., None])[m]
        under = (Y - (ay_ + (by_ - ay_) * tt)) / r  # -1 top .. +1 bottom
        cracks = smoothstep(0.6, 0.75, fbm(rng, shape, 5 * s, 3))
        glow = m * cracks * smoothstep(-0.4, 0.9, under)
        emissive += glow[..., None] * rgb(3.0, 0.95, 0.2)
        albedo[m & (dd > r * 0.8)] *= 0.5

    # ------------------------------------------------------------------- mantel
    mx0, mx1, my0, my1 = MAN
    mm = (X > mx0) & (X < mx1) & (Y > my0) & (Y < my1)
    beam_t = (Y - my0) / (my1 - my0)
    beam = rgb(0.36, 0.2, 0.1) * ((0.7 + 0.6 * noise(rng, shape, 2.5 * s, 150 * s)) * (0.55 + 0.45 * np.maximum(np.sin(np.pi * np.clip(beam_t, 0, 1)), 0) ** 0.4))[..., None]
    beam[(beam_t < 0.06)] *= 1.6
    albedo[mm] = beam[mm]
    # drop shadow onto the stones above
    albedo *= (1 - 0.35 * smoothstep(my0 - 40 * s, my0, Y) * (Y < my0) * (X > mx0) * (X < mx1))[..., None]

    # garland swags hanging off the mantel front, with bulbs
    twinkle = []
    swags = 3
    gx = np.clip((X - mx0) / (mx1 - mx0), 0, 1)
    gpath = my1 + 0.035 * H * np.abs(np.sin(np.pi * swags * gx))
    gthick = 0.012 * H * (0.8 + 0.5 * noise(rng, shape, 6 * s))
    gm = (np.abs(Y - gpath) < gthick) & (X > mx0) & (X < mx1)
    fir = rgb(0.06, 0.16, 0.07) * (0.4 + 0.9 * fbm(rng, shape, 3 * s, 3))[..., None]
    albedo[gm] = fir[gm]
    bulb_cols = [(1.0, 0.25, 0.15), (1.0, 0.72, 0.3), (0.35, 0.85, 0.4), (0.4, 0.55, 1.0), (1.0, 0.85, 0.6)]
    nb = 26
    for i in range(nb):
        gxn = (i + 0.5) / nb
        bx = mx0 + gxn * (mx1 - mx0)
        by = my1 + 0.035 * H * abs(math.sin(math.pi * swags * gxn)) + 0.004 * H * rng.uniform(-1, 1)
        col = bulb_cols[i % len(bulb_cols)]
        d = np.hypot(X - bx, Y - by)
        emissive += (smoothstep(5.5 * s, 2 * s, d))[..., None] * rgb(*col) * 2.5
        twinkle.append([round(bx / W, 5), round(by / H, 5), *col])

    # candles on the mantel
    candles = []
    for cxn, hgt in [(0.372, 0.06), (0.392, 0.042), (0.61, 0.055), (0.628, 0.038)]:
        cx = cxn * W
        top = my0 - hgt * H
        cw = 0.0068 * W
        cm = (np.abs(X - cx) < cw) & (Y > top) & (Y < my0)
        shade = 1 - 0.55 * ((X - cx) / cw) ** 2
        wax = rgb(0.9, 0.82, 0.68) * shade[..., None]
        albedo[cm] = wax[cm]
        # wax glows a touch near the flame
        emissive += (cm * smoothstep(top + 30 * s, top, Y))[..., None] * rgb(0.6, 0.3, 0.1)
        candles.append([round(cx / W, 5), round((top - 0.006 * H) / H, 5)])

    # ------------------------------------------------------------------ outdoors
    sky_t = np.clip(Y / (0.5 * H), 0, 1)
    sky = (rgb(0.008, 0.012, 0.035) * (1 - sky_t)[..., None] + rgb(0.05, 0.07, 0.13) * sky_t[..., None])
    sky *= (0.85 + 0.3 * fbm(rng, shape, 120 * s, 3))[..., None]
    out = sky.copy()
    if v["moon"]:
        for _ in range(900):
            sx_, sy_ = int(rng.random() * W), int(rng.random() * 0.5 * H)
            out[sy_, sx_] += rng.uniform(0.15, 0.9)
        mxp, myp, mr = 0.215 * W, 0.27 * H, 0.016 * W
        md = np.hypot(X - mxp, Y - myp)
        out += (smoothstep(mr + 1.5 * s, mr - 1.5 * s, md) * (0.85 + 0.15 * noise(rng, shape, 6 * s)))[..., None] * rgb(1.6, 1.55, 1.4)
        out += (np.exp(-md / (0.07 * W)) * 0.25)[..., None] * rgb(0.5, 0.6, 0.8)
    horizon = 0.5 * H
    gnd = Y > horizon + 6 * s * noise(rng, shape, 80 * s)
    gt = np.clip((Y - horizon) / (0.15 * H), 0, 1)
    ground = rgb(0.16, 0.2, 0.3) * (1 - gt)[..., None] + rgb(0.42, 0.48, 0.6) * gt[..., None]
    ground *= (0.9 + 0.15 * fbm(rng, shape, 60 * s, 3))[..., None]
    out[gnd] = ground[gnd]

    fog_col = rgb(0.32, 0.36, 0.43)
    layers = [  # count, base y, height range, width ratio, haze, scale
        (90, 0.505, (0.05, 0.1), 0.42, 0.65, 0.4),
        (40, 0.535, (0.13, 0.24), 0.4, 0.35, 0.7),
        (14, 0.63, (0.34, 0.52), 0.38, 0.0, 1.0),
    ]
    for count, base, hr, wr, haze, scl in layers:
        snow_n = noise(rng, shape, 4 * s * scl)
        fine_n = fbm(rng, shape, 6 * s * scl, 3)
        for _ in range(count):
            h = rng.uniform(*hr) * H
            w = h * wr * rng.uniform(0.8, 1.2)
            xc = rng.random() * W
            yb = (base + rng.uniform(-0.01, 0.015)) * H
            top = yb - h
            y0, y1 = max(int(top), 0), min(int(yb), H)
            xa, xb = max(int(xc - w), 0), min(int(xc + w), W)
            if y1 <= y0 or xb <= xa:
                continue
            bY, bX = Y[y0:y1, xa:xb], X[y0:y1, xa:xb]
            rel = np.clip((bY - top) / h, 0, 1)
            tiers = rng.integers(7, 11)
            f = (rel * tiers) % 1.0
            hw = (w / 2) * rel ** 0.85 * (0.5 + 0.5 * f) * (0.85 + 0.3 * snow_n[y0:y1, xa:xb])
            a = np.clip(hw - np.abs(bX - xc), 0, 1.5 * s) / (1.5 * s)
            trunk = (np.abs(bX - xc) < 0.012 * w) & (rel > 0.9)
            a = np.maximum(a, trunk.astype(np.float32))
            moonlit = 0.6 + 0.4 * np.clip((bX - xc) / max(w / 2, 1), -1, 1) * -1  # lit from the moon side
            clump = fine_n[y0:y1, xa:xb]
            snowy = clump > 0.5 + 0.35 * f + 0.15 * (1 - np.abs(bX - xc) / np.maximum(hw, 1))
            col = np.where(snowy[..., None], rgb(0.5, 0.56, 0.68) * moonlit[..., None], rgb(0.015, 0.03, 0.03))
            col = col * (1 - haze) + (sky[y0:y1, xa:xb] * 0.5 + rgb(0.05, 0.06, 0.09)) * haze
            region = out[y0:y1, xa:xb]
            out[y0:y1, xa:xb] = region * (1 - a[..., None]) + col * a[..., None]
    if v["fog"] > 0:
        fogn = fbm(rng, shape, 90 * s, 4)
        f = np.clip(v["fog"] * (0.75 + 0.5 * fogn), 0, 1)[..., None]
        out = out * (1 - f) + fog_col * f

    # -------------------------------------------------------------- windows
    win_mask = np.zeros(shape, bool)
    pane_frost = np.zeros(shape, np.float32)
    trim_w, mull_w = 0.012 * W, 0.0055 * W
    trim_col = rgb(0.5, 0.34, 0.19) * (0.75 + 0.35 * noise(rng, shape, 2 * s, 60 * s))[..., None]
    for (wx0, wx1, wy0, wy1) in WINDOWS:
        frame = (X > wx0 - trim_w) & (X < wx1 + trim_w) & (Y > wy0 - trim_w) & (Y < wy1 + trim_w)
        albedo[frame] = trim_col[frame]
        sill = (X > wx0 - trim_w * 2.2) & (X < wx1 + trim_w * 2.2) & (Y > wy1 + trim_w * 0.6) & (Y < wy1 + trim_w * 2.4)
        sill_col = trim_col * np.where((Y < wy1 + trim_w * 0.95)[..., None], 1.35, 0.8)
        albedo[sill] = sill_col[sill]
        opening = (X > wx0) & (X < wx1) & (Y > wy0) & (Y < wy1)
        cols, rows_ = 2, 3
        pw_, ph_ = (wx1 - wx0) / cols, (wy1 - wy0) / rows_
        lx = (X - wx0) % pw_
        ly = (Y - wy0) % ph_
        mull = (np.minimum(lx, pw_ - lx) < mull_w / 2) | (np.minimum(ly, ph_ - ly) < mull_w / 2)
        glass = opening & ~mull
        albedo[opening & mull] = trim_col[opening & mull] * 0.9
        win_mask |= glass
        # frost creeping in from each pane's corners and snow banked on the outer sill
        ex = np.minimum(lx, pw_ - lx) / pw_
        ey = np.minimum(ly, ph_ - ly) / ph_
        corner = 0.55 * np.exp(-np.minimum(ex, ey) * 24) * (0.3 + 0.7 * fbm(rng, shape, 6 * s, 4))
        pane_frost += corner * glass
        bank_top = wy1 - (0.03 + 0.02 * noise(rng, shape, 30 * s)) * H
        bank = glass & (Y > bank_top)
        out[bank] = (rgb(0.55, 0.6, 0.72) * (0.85 + 0.2 * noise(rng, shape, 5 * s))[..., None])[bank]

    # ------------------------------------------------------------------ lighting
    fcy = fby - 0.045 * H
    r = np.hypot(X - fcx, (Y - fcy) * 1.15) / H
    warm = 1.7 / (1 + (r / 0.12) ** 2) + 0.1 / (1 + (r / 0.5) ** 2)
    # the breast face above the opening sits behind the light; floor in front catches it
    on_breast = (X > CH0) & (X < CH1) & (Y < fat)
    warm = np.where(on_breast, warm * (0.45 + 0.4 * smoothstep(0.2 * H, fat, Y)), warm)
    warm = np.where(fl, warm * 1.3, warm)
    warm *= v["fire"]
    warm_col = rgb(1.0, 0.52, 0.22)
    ambient = rgb(0.03, 0.035, 0.05)
    # cool moonlight pooling on the floor under each window
    moon = np.zeros(shape, np.float32)
    for (wx0, wx1, wy0, wy1) in WINDOWS:
        cxw = (wx0 + wx1) / 2
        dfl = np.hypot((X - cxw) / (0.12 * W), (Y - 0.86 * H) / (0.04 * H))
        moon += 0.25 * np.exp(-dfl ** 2) * fl
        moon += 0.1 * np.exp(-((X - cxw) / (0.15 * W)) ** 2 - ((Y - (wy0 + wy1) / 2) / (0.3 * H)) ** 2)
    if not v["moon"]:
        moon *= 0.6
    light = ambient + warm[..., None] * warm_col + moon[..., None] * rgb(0.45, 0.55, 0.8)
    interior = albedo * light

    # firebox interior is lit mostly by its own embers
    fb_light = np.exp(-np.maximum(fby - Y, 0) / (0.08 * H))[..., None] * rgb(1.6, 0.6, 0.2) + 0.08
    interior[fire_mask] = (albedo * fb_light)[fire_mask]

    img = interior + emissive
    glass_light = out * 1.0 + pane_frost[..., None] * rgb(0.35, 0.4, 0.5)
    # faint reflection of the warm room on the glass
    refl = 0.05 * warm[..., None] * warm_col * (0.6 + 0.4 * noise(rng, shape, 200 * s))[..., None]
    img[win_mask] = (glass_light + refl)[win_mask]

    # --------------------------------------------------------------- post
    bright = np.clip(img - 0.8, 0, None)
    bloom = ndimage.gaussian_filter(bright, sigma=(18 * s, 18 * s, 0)) * 0.9
    bloom += ndimage.gaussian_filter(bright, sigma=(70 * s, 70 * s, 0)) * 0.6
    img = img + bloom
    vig = 1 - 0.55 * smoothstep(0.35, 1.05, np.hypot((X / W - 0.5) * 1.2, Y / H - 0.5) * 1.6)
    img *= vig[..., None]
    img = 1 - np.exp(-img * 1.6)  # gentle filmic shoulder
    img = np.clip(img, 0, 1) ** (1 / 1.9)
    img += (rng.standard_normal(shape).astype(np.float32) * 0.012)[..., None]
    img = np.clip(img, 0, 1)

    # firelight map for the flicker layer: how much of each pixel's brightness came from the fire
    lf = (albedo.mean(axis=2) * warm) * ~fire_mask * ~win_mask
    lf = ndimage.gaussian_filter(lf, 4 * s)
    lf = np.clip(lf / np.percentile(lf, 99.5), 0, 1) ** 0.8

    fire_rect = [fx0 / W, fat / H, (fx1 - fx0) / W, (fby - fat) / H]
    return dict(
        img=img, W=W, H=H, fire_mask=fire_mask, win_mask=win_mask, light=lf,
        fire_rect=fire_rect, fire_base=(fby - 0.055 * H) / H, candles=candles, twinkle=twinkle,
    )


def save_mask(arr, path, size):
    a = Image.fromarray((np.clip(arr.astype(np.float32), 0, 1) * 255).astype(np.uint8), "L").resize(size, Image.LANCZOS)
    white = Image.new("L", size, 255)
    Image.merge("LA", (white, a)).save(path, optimize=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--variant", choices=VARIANTS.keys(), default="fireside")
    ap.add_argument("--width", type=int, default=4416)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    v = VARIANTS[a.variant]
    os.makedirs(a.out, exist_ok=True)
    r = render(v, a.width)
    W, H = r["W"], r["H"]
    plate = Image.fromarray((r["img"] * 255).astype(np.uint8), "RGB")
    plate.save(os.path.join(a.out, "plate.jpg"), quality=90, optimize=True, progressive=True)
    plate.resize((960, 540), Image.LANCZOS).save(os.path.join(a.out, "thumb.jpg"), quality=85)
    save_mask(r["fire_mask"], os.path.join(a.out, "mask_fire.png"), (W // 2, H // 2))
    save_mask(r["win_mask"], os.path.join(a.out, "mask_window.png"), (W // 2, H // 2))
    save_mask(r["light"], os.path.join(a.out, "light_fire.png"), (W // 4, H // 4))
    x, y, w, h = r["fire_rect"]
    manifest = {
        "id": v["id"],
        "title": v["title"],
        "subtitle": v["subtitle"],
        "plate": "plate.jpg",
        "thumbnail": "thumb.jpg",
        "overscan": OVERSCAN,
        "layers": [
            {"kind": "lightFlicker", "map": "light_fire.png", "color": [1.0, 0.55, 0.25], "intensity": 0.28 * v["fire"]},
            {"kind": "fire", "mask": "mask_fire.png", "rect": [round(x, 5), round(y, 5), round(w, 5), round(h, 5)],
             "baseY": round(r["fire_base"], 5), "intensity": v["fire"]},
            {"kind": "snow", "mask": "mask_window.png", "density": v["snow_density"], "wind": v["wind"]},
            {"kind": "candles", "points": r["candles"]},
            {"kind": "twinkle", "points": r["twinkle"]},
        ],
        "audio": {"music": v["music"], "ambience": ["fire"] + (["wind"] if v["wind"] > 0.5 else [])},
    }
    with open(os.path.join(a.out, "scene.json"), "w") as f:
        json.dump(manifest, f, indent=2)
    print("wrote", a.out, W, H)


if __name__ == "__main__":
    main()
