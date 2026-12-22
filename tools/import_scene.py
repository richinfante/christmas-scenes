#!/usr/bin/env python3
"""Import an existing (e.g. AI-generated) image as a scene pack.

    import_scene.py <scene-id> <source image> <out dir>

Per-scene settings live in SCENES below: rough window polygons (glass is then separated from the
interior by colour: outdoor night is blue, the room is warm), firebox polygon, candle flame
points, regions to search for twinkling lights. Writes plate.jpg, thumb.jpg, mask_window.png,
mask_fire.png, light_fire.png and scene.json in the same format as generate_cabin.py.
"""
import argparse
import json
import os

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage

# Coordinates are in source pixels (the plates below are 2576x1444).
SCENES = {
    "cabin-bedroom": dict(
        title="Bedroom Window",
        subtitle="Snow over the ridge, a candle on the sill",
        music=["christmas"],
        overscan=1.12,
        windows=[[(238, 182), (545, 182), (545, 930), (238, 930)],
                 [(565, 160), (1580, 160), (1580, 942), (565, 942)],
                 [(1600, 182), (1915, 182), (1915, 925), (1600, 925)]],
        # a ridge and pines beyond the glass: slightly smaller flakes
        snow=dict(density=1.0, wind=0.2, scale=0.75, top=-0.03, bottom=0.72),
        candles=[(282, 860), (326, 851)],
        candle_intensity=0.45,
        # warm light that breathes with the candle
        light_sources=[((285, 860), 260, 1.0)],
        light_intensity=0.18,
    ),
    "aframe-loft": dict(
        title="A-Frame Loft",
        subtitle="Tree lit, fire going, pines outside",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=2576,
        # right edge follows the inside of the A-frame's diagonal beam (x ≈ 1268 + 0.48·y)
        windows=[[(770, 0), (1268, 0), (1748, 1000), (1745, 1105), (735, 1105), (290, 875)]],
        # hand-placed: mullion, spotlight beam + fixtures, railing, posts, floor lamp
        occluders=[[(1066, 0), (1096, 0), (1096, 890), (1066, 890)],
                   [(625, 110), (1465, 200), (1465, 245), (625, 152)],
                   [(970, 95), (1325, 125), (1325, 210), (970, 185)],
                   [(265, 855), (1725, 855), (1725, 892), (265, 892)],
                   [(1480, 880), (1505, 880), (1505, 1105), (1480, 1105)],
                   [(1643, 728), (1668, 688), (1692, 686), (1708, 728)],
                   # the Christmas tree in front of the glass (solid silhouette incl. star)
                   [(510, 405), (537, 398), (575, 445), (556, 505), (600, 578), (635, 645), (682, 725),
                    (708, 785), (716, 858), (736, 952), (750, 1045), (764, 1125), (310, 1125), (364, 860),
                    (356, 780), (390, 678), (430, 565), (484, 498), (510, 458)],
                   [(1582, 822), (1625, 788), (1658, 808), (1642, 852), (1594, 854)],
                   [(1700, 728), (1718, 728), (1722, 1010), (1704, 1010)]],
        # the forest is well beyond the glass: small, distant flakes only
        snow=dict(density=1.0, wind=0.15, depths=[0.0, 0.3], scale=0.5, top=-0.03, bottom=0.82),
        # branches outside pick up warm room light
        glass=dict(dark_lum=90, dark_rb=24, max_hole=8000),
        # inner glass opening only (not the metal frame), slightly skewed to follow the angled wall;
        # the poker stand in front of the glass is cut out
        # the plate has no painted fire: flames rise from behind the log pile and over its front
        fire=dict(polygon=[(1889, 866), (2138, 860), (2138, 1017), (1889, 1022)], base_y=1000, intensity=1.3,
                  flame_width=175,
                  occluders=[[(2100, 840), (2134, 840), (2134, 1030), (2100, 1030)],
                             [(1932, 990), (1960, 980), (1990, 972), (2040, 984), (2100, 990),
                              (2100, 1020), (1932, 1020)]],
                  front=dict(base_y=986, intensity=0.9, mid_y=1004)),
        candles=[(1851, 677), (1830, 680), (1207, 1083), (1227, 1076)],
        candle_intensity=0.45,
        twinkle_regions=[(370, 420, 745, 1035)],
        light_sources=[((2010, 960), 900, 1.0)],
        light_intensity=0.22,
    ),
    "snowy-pines": dict(
        title="Snow in the Pines",
        subtitle="A moonlit clearing, deep in the forest",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        snow_layers=[
            # far: tiny slow flakes, only where the distant forest and sky show through
            dict(name="far", density=0.55, wind=0.12, depths=[0.0, 0.18], top=-0.02, bottom=0.8,
                 polygons=[[(1875, 0), (3370, 0), (3295, 730), (3385, 1530), (3640, 2040), (3675, 2420),
                            (1710, 2475), (2040, 1965), (1985, 1090), (1930, 440)]]),
            # mid: everywhere, a little parallax
            dict(name="mid", density=0.7, wind=0.12, depths=[0.5], top=-0.05, bottom=1.05, parallax=0.12),
            # near: a few large soft out-of-focus flakes in front of everything
            dict(name="near", density=0.3, wind=0.12, depths=[1.0], top=-0.08, bottom=1.1, parallax=0.3),
        ],
    ),
    "mountain-lake": dict(
        title="Moonlit Peaks",
        subtitle="Snow over the lake, mountains in the clouds",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        snow_layers=[
            # far: sky, peaks, the distant tree line and the middle of the lake; the near pines on
            # both sides and the foreground water/banks hide them
            dict(name="far", density=0.6, wind=0.25, depths=[0.0, 0.18], top=-0.02, bottom=0.88,
                 polygons=[[(0, 0), (5824, 0), (5824, 983), (5460, 1492), (5169, 1747), (4841, 2002),
                            (4514, 2184), (4295, 2548), (4186, 2766), (2038, 2803), (1966, 2548),
                            (1747, 2330), (1383, 2184), (1092, 1966), (764, 1711), (437, 1529), (0, 1092)]]),
            dict(name="mid", density=0.7, wind=0.25, depths=[0.5], top=-0.05, bottom=1.05, parallax=0.12),
            dict(name="near", density=0.3, wind=0.25, depths=[1.0], top=-0.08, bottom=1.1, parallax=0.3),
        ],
    ),
    "pines-stag": dict(
        title="The Stag",
        subtitle="Something watching from the clearing",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        snow_layers=[
            # far: the misty corridor down to the clearing, minus the stag standing in it
            dict(name="far", density=0.6, wind=0.1, depths=[0.0, 0.18], top=-0.02, bottom=0.85,
                 polygons=[[(2550, 0), (3350, 0), (3300, 700), (3420, 1300), (3500, 1900), (3560, 2300),
                            (3650, 2650), (1750, 2650), (1850, 2200), (2000, 1700), (2250, 1250), (2450, 800),
                            (2520, 300)]],
                 holes=[[(2700, 2290), (3075, 2290), (3070, 2745), (2685, 2745)]]),
            dict(name="mid", density=0.6, wind=0.1, depths=[0.5], top=-0.05, bottom=1.05, parallax=0.12),
            dict(name="near", density=0.28, wind=0.1, depths=[1.0], top=-0.08, bottom=1.1, parallax=0.3),
        ],
    ),
    # Coordinates were traced on a 1456-wide preview of the same image.
    "pines-clearing": dict(
        title="Midnight Clearing",
        subtitle="Deep snow under the pines",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=1456,
        snow_layers=[
            # far: the sky gap and the distant tree line in the middle
            dict(name="far", density=0.6, wind=0.12, depths=[0.0, 0.18], top=-0.02, bottom=0.85,
                 polygons=[[(495, 0), (905, 0), (960, 150), (1010, 350), (1020, 560), (1000, 665), (560, 670),
                            (510, 560), (520, 350), (500, 120)]]),
            dict(name="mid", density=0.7, wind=0.12, depths=[0.5], top=-0.05, bottom=1.05, parallax=0.12),
            dict(name="near", density=0.3, wind=0.12, depths=[1.0], top=-0.08, bottom=1.1, parallax=0.3),
        ],
    ),
    # Christmas Cabin, plates 3 and 4 (flame-free fireplaces). Coordinates in 2576-wide pixels.
    "cabin-greatroom": dict(
        title="Great Room",
        subtitle="A tall window on the pines",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=2576,
        windows=[[(100, 898), (100, 195), (423, 45), (462, 0), (930, 0), (1203, 312), (1203, 898)],
                 [(1650, 390), (1768, 390), (1768, 870), (1650, 870)]],
        occluders=[
            # Christmas tree (with star)
            [(1400, 255), (1445, 255), (1460, 320), (1500, 380), (1550, 440), (1570, 520), (1590, 580), (1600, 660),
             (1620, 730), (1640, 790), (1680, 870), (1660, 930), (1660, 1020), (1160, 1020), (1160, 980), (1200, 930),
             (1210, 870), (1230, 790), (1260, 700), (1285, 560), (1315, 470), (1360, 390), (1400, 320)],
            # floor lamp: shade, arm, pole
            [(50, 560), (232, 560), (232, 672), (50, 672)],
            [(60, 668), (150, 668), (150, 705), (60, 705)],
            [(25, 668), (72, 668), (72, 905), (25, 905)],
            # leather armchair back
            [(150, 822), (200, 812), (480, 820), (495, 905), (150, 905)],
            # window frame: beam between the gable panes and the big pane, and the upper mullions
            [(100, 258), (1203, 322), (1203, 402), (100, 340)],
            [(418, 0), (466, 0), (466, 300), (418, 300)],
            [(926, 0), (966, 0), (966, 330), (926, 330)],
        ],
        glass=dict(dark_lum=80, dark_rb=18, max_hole=4000, dividers=True, erode=4),
        snow=dict(density=1.0, wind=0.15, scale=0.55, top=-0.03, bottom=0.72),
        fire=dict(polygon=[(1928, 768), (2245, 768), (2245, 952), (1928, 952)], base_y=925, intensity=1.5,
                  flame_width=265,
                  occluders=[[(1978, 902), (2100, 898), (2242, 905), (2242, 950), (1978, 950)]],
                  front=dict(base_y=902, intensity=1.0, mid_y=925)),
        candles=[(2288, 495), (2189, 522), (2091, 532), (1995, 540), (1836, 545), (1936, 553),
                 (1809, 919), (2330, 940), (1768, 955), (2269, 980), (218, 1013), (1040, 1031)],
        candle_intensity=0.4,
        twinkle_regions=[(1160, 250, 1690, 1040)],
        light_sources=[((2086, 880), 950, 1.0), ((218, 1030), 260, 0.35)],
        light_intensity=0.24,
    ),
    "cabin-starlit": dict(
        title="Starlit Lodge",
        subtitle="Blue lights and a quiet fire",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=2576,
        windows=[[(0, 0), (166, 0), (166, 832), (0, 832)],                                  # far left
                 [(309, 0), (956, 0), (956, 897), (309, 897)],                              # big window + clerestory
                 [(1050, 105), (1177, 234), (1050, 234)],                                   # small gable pane
                 [(1053, 332), (1261, 332), (1261, 897), (1053, 897)],                      # behind the tree
                 [(1435, 350), (1645, 350), (1645, 900), (1435, 900)]],                     # gridded window
        occluders=[
            # Christmas tree (with star)
            [(832, 30), (884, 30), (897, 130), (910, 195), (936, 312), (975, 390), (1014, 494), (1040, 598),
             (1079, 676), (1118, 780), (1144, 858), (1144, 1000), (559, 1000), (572, 910), (624, 780), (663, 702),
             (702, 611), (728, 520), (754, 416), (780, 312), (806, 195), (819, 130)],
            # floor lamp (left): shade and pole
            [(0, 510), (262, 510), (262, 672), (0, 672)],
            [(105, 668), (148, 668), (148, 840), (105, 840)],
            # leather armchair (left)
            [(0, 826), (335, 826), (385, 1000), (0, 1000)],
            # window frames (moonlit blue, so the colour test can't tell them from glass)
            [(0, 56), (166, 56), (166, 197), (0, 197)],               # far-left header
            # header beam between the clerestory and the big pane (the night sky above it is about
            # as dark as the beam, so divider detection can't see it)
            [(300, 116), (676, 116), (676, 148), (962, 148), (962, 238), (300, 238)],
            [(676, 0), (962, 0), (962, 60), (676, 60)],               # top frame of the right clerestory pane
            [(309, 343), (956, 370), (956, 396), (309, 372)],         # transom
            [(658, 240), (684, 240), (684, 396), (658, 396)],         # mullion
            [(670, 0), (694, 0), (694, 186), (670, 186)],             # clerestory mullion
            [(1053, 418), (1261, 418), (1261, 446), (1053, 446)],     # transom behind the tree
        ],
        glass=dict(dark_lum=70, dark_rb=14, max_hole=3000, dividers=True, erode=3),
        snow=dict(density=1.0, wind=0.15, scale=0.55, top=-0.03, bottom=0.72),
        fire=dict(polygon=[(1793, 785), (1975, 785), (1975, 920), (1793, 920)], base_y=908, intensity=1.3,
                  flame_width=170,
                  occluders=[[(1800, 897), (1972, 895), (1972, 920), (1800, 920)]],
                  front=dict(base_y=897, intensity=0.9, mid_y=909)),
        candles=[(2007, 428), (1779, 491), (1742, 484), (1693, 522), (1682, 908), (1702, 938), (1945, 950),
                 (1988, 955), (1568, 982)],
        candle_intensity=0.4,
        twinkle_regions=[(560, 30, 1145, 1000), (1650, 560, 2100, 700)],
        light_sources=[((1884, 860), 750, 1.0), ((1568, 985), 260, 0.4)],
        light_intensity=0.22,
    ),
    "yule-stockings": dict(
        title="Stockings Hung",
        subtitle="Five stockings and a crackling fire",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=2576,
        # the opening below the stockings that hang into it
        fire=dict(polygon=[(1050, 800), (1537, 800), (1537, 1203), (1050, 1203)], base_y=1070, intensity=1.6,
                  flame_width=380,
                  occluders=[[(1101, 1036), (1300, 1030), (1478, 1032), (1478, 1112), (1101, 1112)]],
                  front=dict(base_y=1034, intensity=1.0, mid_y=1072)),
        candles=[(762, 1092), (862, 1156), (1950, 1050), (1858, 1148), (1768, 1180)],
        candle_intensity=0.4,
        twinkle_regions=[(0, 0, 620, 1250), (1950, 260, 2500, 1100), (450, 130, 2200, 300)],
        light_sources=[((1290, 1080), 1100, 1.0)],
        light_intensity=0.26,
    ),
    # Coordinates for the two fireplace plates are in 2576-wide pixels (coords_width).
    "yule-stove": dict(
        title="Wood Stove",
        subtitle="Stockings hung, snow at the window",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=2576,
        windows=[[(0, 0), (134, 0), (134, 750), (0, 750)]],
        snow=dict(density=0.9, wind=0.15, top=-0.03, bottom=0.6),
        fire=dict(polygon=[(1118, 762), (1150, 736), (1220, 722), (1300, 718), (1380, 722), (1445, 736),
                           (1475, 762), (1475, 958), (1118, 958)], base_y=918, intensity=1.5,
                  flame_width=300,  # the log, not the whole glass
                  # the log sits in front of the fire: flames start behind it and rise above
                  occluders=[[(1155, 893), (1300, 888), (1437, 890), (1437, 954), (1155, 956)]],
                  # and lower flames licking up over the front of the log
                  front=dict(base_y=895, intensity=0.9, mid_y=928)),
        candles=[(703, 158), (755, 112), (890, 214), (1659, 222), (1784, 102), (1823, 120),
                 (2384, 116), (2445, 104), (2535, 128), (2097, 545), (2142, 578), (2051, 778), (2132, 766)],
        candle_intensity=0.4,
        twinkle_regions=[(120, 60, 690, 1000), (640, 270, 1950, 420)],
        light_sources=[((1296, 860), 900, 1.0)],
        light_intensity=0.24,
    ),
    "nativity": dict(
        title="O Holy Night",
        subtitle="The star over Bethlehem",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=2576,
        # sky: the brightest stars twinkle; the hillside, palms and stable are left alone
        stars=dict(regions=[(0, 0, 2576, 1000)], limit=300, exclude=[(1160, 312, 140)],
                   hero=[(1160, 312, 9.0)]),
        # a tiny live fire on the campfire to the right of the stable
        fire=dict(polygon=[(1630, 1170), (1730, 1170), (1730, 1252), (1630, 1252)], base_y=1246, intensity=0.55,
                  flame_width=34),
        candles=[(1160, 1074)],
        candle_intensity=0.35,
        light_sources=[((1160, 1230), 420, 1.0), ((1680, 1240), 300, 0.7)],
        light_intensity=0.22,
    ),
    "nativity-magi": dict(
        title="We Three Kings",
        subtitle="Following yonder star",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=2576,
        stars=dict(regions=[(0, 0, 2576, 880)], limit=300, exclude=[(1285, 365, 150), (645, 212, 30)],
                   hero=[(1285, 365, 9.0)]),
        # the kings' lanterns and the light around the manger
        candles=[(523, 1176), (722, 1160)],
        candle_intensity=0.35,
        # lit windows and doorways in the town
        twinkle_regions=[(1700, 960, 2576, 1200)],
        light_sources=[((1278, 1215), 380, 1.0), ((620, 1200), 260, 0.6)],
        light_intensity=0.2,
    ),
    "yule-hearth": dict(
        title="Brick Hearth",
        subtitle="A yule log, lanterns lit",
        music=["christmas"],
        overscan=1.12,
        max_width=4416,
        deband=False,
        coords_width=2576,
        fire=dict(polygon=[(918, 640), (960, 606), (1080, 586), (1290, 578), (1500, 586), (1620, 606),
                           (1665, 640), (1665, 1212), (918, 1212)], base_y=1112, intensity=1.8,
                  flame_width=430,  # the log, not the whole firebox
                  # the plate has no painted fire: flames rise from behind the log...
                  occluders=[[(1088, 1092), (1150, 1083), (1300, 1080), (1450, 1081), (1507, 1088),
                              (1507, 1156), (1088, 1158)]],
                  # ...and lick up over its front edge
                  front=dict(base_y=1084, intensity=1.4, mid_y=1122)),
        candles=[(261, 203), (319, 194), (383, 206), (707, 178), (318, 1154), (495, 1128),
                 (631, 1266), (1945, 1260), (2081, 1132)],
        candle_intensity=0.4,
        twinkle_regions=[(2180, 0, 2576, 1300), (960, 0, 1600, 270)],
        light_sources=[((1290, 1000), 950, 1.0)],
        light_intensity=0.26,
    ),
}


def scale_config(cfg, k):
    """Copy of a scene config with every coordinate multiplied by k."""
    if k == 1:
        return cfg
    pt = lambda p: (p[0] * k, p[1] * k)
    polys = lambda ps: [[pt(p) for p in poly] for poly in ps]
    c = dict(cfg)
    for key in ("windows", "occluders"):
        if key in c:
            c[key] = polys(c[key])
    if "fire" in c:
        c["fire"] = dict(c["fire"], polygon=[pt(p) for p in c["fire"]["polygon"]], base_y=c["fire"]["base_y"] * k,
                         occluders=polys(c["fire"].get("occluders", [])))
        if c["fire"].get("front"):
            c["fire"]["front"] = dict(c["fire"]["front"], base_y=c["fire"]["front"]["base_y"] * k)
            if c["fire"]["front"].get("mid_y"):
                c["fire"]["front"]["mid_y"] *= k
        if c["fire"].get("flame_width"):
            c["fire"]["flame_width"] *= k
    if "candles" in c:
        c["candles"] = [pt(p) for p in c["candles"]]
    if "twinkle_regions" in c:
        c["twinkle_regions"] = [tuple(v * k for v in r) for r in c["twinkle_regions"]]
    if "stars" in c:
        st = c["stars"]
        c["stars"] = dict(st, regions=[tuple(v * k for v in r) for r in st["regions"]],
                          exclude=[(x * k, y * k, r * k) for x, y, r in st.get("exclude", [])],
                          hero=[(x * k, y * k, size) for x, y, size in st.get("hero", [])])
    if "light_sources" in c:
        c["light_sources"] = [(pt(center), radius * k, strength) for center, radius, strength in c["light_sources"]]
    if "snow_layers" in c:
        c["snow_layers"] = [dict(sl, polygons=polys(sl["polygons"]), holes=polys(sl.get("holes", [])))
                            if sl.get("polygons") else sl for sl in c["snow_layers"]]
    return c


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MASKS = os.path.join(ROOT, "art", "masks")


def painted_glass(path, size):
    """Glass from a hand-painted mask: pure green (#00FF00, with tolerance for soft brush
    edges) is glass. Any resolution with the plate's aspect ratio."""
    a = np.asarray(Image.open(path).convert("RGB").resize(size, Image.NEAREST)).astype(np.int32)
    glass = (a[..., 1] > 200) & (a[..., 0] < 100) & (a[..., 2] < 100)
    # Fill pinholes the painting missed (e.g. specks where lights outside showed through), but
    # never anything bigger than a small dot.
    holes = ndimage.binary_fill_holes(glass) & ~glass
    lab, n = ndimage.label(holes)
    if n:
        sizes = ndimage.sum(holes, lab, range(1, n + 1))
        glass |= np.isin(lab, 1 + np.flatnonzero(sizes <= (size[0] / 4416) ** 2 * 400))
    return glass


def polygon_mask(size, polys):
    img = Image.new("L", size, 0)
    d = ImageDraw.Draw(img)
    for p in polys:
        d.polygon(p, fill=255)
    return np.asarray(img) > 0


def deband(rgb):
    """Soften palette posterization in flat areas only, then add fine grain to hide steps."""
    f = rgb.astype(np.float32)
    smooth = ndimage.gaussian_filter(f, sigma=(2.2, 2.2, 0))
    lum = f.mean(axis=2)
    grad = np.hypot(ndimage.sobel(lum, 0), ndimage.sobel(lum, 1))
    flat = np.clip(1 - grad / 60.0, 0, 1)[..., None]
    out = f * (1 - flat) + smooth * flat
    out += np.random.default_rng(1).normal(0, 1.2, out.shape[:2])[..., None]
    return np.clip(out, 0, 255).astype(np.uint8)


def window_mask(rgb, polys, dark_lum=75, dark_rb=14, max_hole=2500):
    a = rgb.astype(np.int32)
    r, b = a[..., 0], a[..., 2]
    lum = a.mean(axis=2)
    region = polygon_mask((rgb.shape[1], rgb.shape[0]), polys)
    # Outdoors is blue. Dark trunks/branches pick up a warm cast, so dark near-neutral pixels count
    # too; frames and mullions stay out because they're strongly red (r - b > ~20).
    glass = region & ((b - r > -4) | ((lum < dark_lum) & (r - b < dark_rb)))
    glass = ndimage.binary_opening(glass, iterations=2)
    glass = ndimage.binary_closing(glass, iterations=3)
    # Drop specks, then fill small holes (painted flakes, reflections) but not large objects.
    lab, n = ndimage.label(glass)
    sizes = ndimage.sum(glass, lab, range(1, n + 1))
    glass = np.isin(lab, 1 + np.flatnonzero(sizes > 4000))
    holes = ndimage.binary_fill_holes(glass) & ~glass
    hl, hn = ndimage.label(holes)
    hsizes = ndimage.sum(holes, hl, range(1, hn + 1))
    glass |= np.isin(hl, 1 + np.flatnonzero(hsizes < max_hole))
    return glass & region


def remove_dividers(rgb, glass, polys, contrast=0.8, frac=0.6, span=None, widen=2):
    """Cut window dividers (mullions, transoms, beams, frame edges) out of the glass mask.

    A divider is a straight line, spanning (nearly) the whole window, that's darker than what's
    just beside it along most of its length. Each pixel is compared with the median of its
    neighbours across the line (`span` pixels, wide enough to see past a thick beam); a column
    (or row) qualifies when at least `frac` of it is darker than `contrast` x that median. Trees
    and trunks outside are rarely darker than their surroundings along an entire straight line.
    """
    lum = rgb.astype(np.float32).mean(axis=2)
    H, W = glass.shape
    span = span or max(61, round(320 * W / 4416)) | 1
    dividers = np.zeros_like(glass)
    for poly in polys:
        region = polygon_mask((W, H), [poly])
        ys, xs = np.nonzero(region)
        if len(ys) == 0:
            continue
        y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
        reg = region[y0:y1, x0:x1]
        sub = lum[y0:y1, x0:x1]
        found = np.zeros_like(reg)
        # vertical dividers: darker than neighbours to the left/right
        across = ndimage.median_filter(sub, size=(1, span), mode="nearest")
        darker = (sub < across * contrast) & reg
        col_n = reg.sum(axis=0)
        cols = (darker.sum(axis=0) >= frac * col_n) & (col_n > 0.3 * reg.shape[0])
        found[:, cols] = True
        # horizontal dividers: darker than neighbours above/below
        across = ndimage.median_filter(sub, size=(span, 1), mode="nearest")
        darker = (sub < across * contrast) & reg
        row_n = reg.sum(axis=1)
        rows = (darker.sum(axis=1) >= frac * row_n) & (row_n > 0.3 * reg.shape[1])
        found[rows, :] = True
        dividers[y0:y1, x0:x1] |= found & reg
    if widen:
        dividers = ndimage.binary_dilation(dividers, iterations=widen)
    return glass & ~dividers


def find_lights(rgb, regions, limit=120):
    """Small bright warm blobs (fairy lights, ornament glints) inside the given regions."""
    a = rgb.astype(np.int32)
    area = (rgb.shape[1] / 2576) ** 2  # size limits were tuned on 2576-wide plates
    hot = (a[..., 0] > 200) & (a[..., 1] > 140)
    lab, n = ndimage.label(hot)
    pts = []
    for i, sl in enumerate(ndimage.find_objects(lab)):
        size = (lab[sl] == i + 1).sum()
        if not 6 * area <= size <= 150 * area:
            continue
        y, x = (sl[0].start + sl[0].stop) / 2, (sl[1].start + sl[1].stop) / 2
        if any(x0 <= x <= x1 and y0 <= y <= y1 for x0, y0, x1, y1 in regions):
            c = a[int(y), int(x)] / 255.0
            pts.append((x, y, *[round(float(v), 3) for v in c]))
    # Keep an even spread if there are too many.
    return pts[:: max(1, len(pts) // limit + (len(pts) % limit > 0))] if len(pts) > limit else pts


def find_stars(rgb, regions, limit=300, exclude=()):
    """Point stars: pixels much brighter than their surroundings, any colour. Returns the
    `limit` brightest as (x, y, r, g, b, size), size 1 for a faint star up to ~2 for the brightest."""
    a = rgb.astype(np.float32)
    lum = a.max(axis=2)
    peak = lum - ndimage.median_filter(lum, size=max(5, round(9 * rgb.shape[1] / 4416)) | 1)
    hot = (peak > 60) & (lum > 90)
    lab, n = ndimage.label(hot)
    if not n:
        return []
    heights = ndimage.maximum(peak, lab, range(1, n + 1))
    centers = ndimage.center_of_mass(hot, lab, range(1, n + 1))
    stars = []
    for (y, x), h in zip(centers, heights):
        if not any(x0 <= x <= x1 and y0 <= y <= y1 for x0, y0, x1, y1 in regions):
            continue
        if any(np.hypot(x - ex, y - ey) < r for ex, ey, r in exclude):
            continue
        c = a[int(y), int(x)] / 255.0
        c = c / max(c.max(), 1e-3)  # hue only; brightness comes from the sprite
        stars.append((float(h), x, y, *[round(float(v), 3) for v in c]))
    stars.sort(reverse=True)
    stars = stars[:limit]
    top = stars[0][0] if stars else 1
    return [(x, y, r, g, b, round(1 + h / top, 2)) for h, x, y, r, g, b in stars]


def save_mask(arr, path, size):
    a = Image.fromarray((np.clip(arr.astype(np.float32), 0, 1) * 255).astype(np.uint8), "L").resize(size, Image.LANCZOS)
    Image.merge("LA", (Image.new("L", size, 255), a)).save(path, optimize=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("scene", choices=SCENES.keys())
    ap.add_argument("source")
    ap.add_argument("out")
    ap.add_argument("--no-deband", action="store_true")
    ap.add_argument("--export-window-mask", action="store_true",
                    help="also write art/masks/<scene>-window-start.png: the plate with the current glass in green")
    args = ap.parse_args()
    cfg = SCENES[args.scene]
    os.makedirs(args.out, exist_ok=True)

    img = Image.open(args.source).convert("RGB")
    source_width = img.width
    if cfg.get("max_width") and img.width > cfg["max_width"]:
        img = img.resize((cfg["max_width"], round(img.height * cfg["max_width"] / img.width)), Image.LANCZOS)
    # Coordinates in SCENES are in source pixels, or in `coords_width`-wide pixels if given;
    # map them all onto the plate once here.
    cfg = scale_config(cfg, img.width / cfg.get("coords_width", source_width))
    rgb = np.asarray(img)
    H, W = rgb.shape[:2]
    plate = rgb if args.no_deband or not cfg.get("deband", True) else deband(rgb)
    Image.fromarray(plate).save(os.path.join(args.out, "plate.jpg"), quality=93, optimize=True, progressive=True)
    Image.fromarray(plate).resize((960, round(960 * H / W)), Image.LANCZOS).save(os.path.join(args.out, "thumb.jpg"), quality=85)

    layers = []

    # Firelight / candlelight: luminance-weighted falloff, so lit surfaces breathe and dark ones don't.
    lum = rgb.astype(np.float32).mean(axis=2) / 255.0
    Y, X = np.mgrid[0:H, 0:W].astype(np.float32)
    light = np.zeros((H, W), np.float32)
    for (cx, cy), radius, strength in cfg.get("light_sources", []):
        light += strength / (1 + (np.hypot(X - cx, Y - cy) / radius) ** 2)
    glass = np.zeros((H, W), bool)
    painted_path = os.path.join(MASKS, f"{args.scene}-window.png")
    painted = os.path.exists(painted_path)
    if painted:
        # Hand-painted mask: pure green (#00FF00) marks the glass. Overrides automatic detection.
        # The painting is authoritative: occluders are skipped (it already leaves them unpainted).
        glass = painted_glass(painted_path, (W, H))
        print(f"  window mask from {os.path.relpath(painted_path, ROOT)}")
    elif "windows" in cfg:
        gopts = dict(cfg.get("glass", {}))
        dividers = gopts.pop("dividers", False)
        erode = gopts.pop("erode", 0)
        glass = window_mask(rgb, cfg["windows"], **gopts)
        if dividers:
            glass = remove_dividers(rgb, glass, cfg["windows"], widen=max(1, round(2 * W / 2576)))
        if erode:
            # pull the glass edge in from the frame so snow never overlaps it
            glass = ndimage.binary_erosion(glass, iterations=max(1, round(erode * W / 2576)))
        if cfg.get("occluders"):
            glass &= ~polygon_mask((W, H), cfg["occluders"])
    if cfg.get("light_sources"):
        light = ndimage.gaussian_filter(light * lum * ~glass, 3)
        light = np.clip(light / max(np.percentile(light, 99.7), 1e-6), 0, 1)
        save_mask(light, os.path.join(args.out, "light_fire.png"), (W // 4, H // 4))
        layers.append({"kind": "lightFlicker", "map": "light_fire.png", "color": [1.0, 0.55, 0.25], "intensity": cfg["light_intensity"]})

    if "fire" in cfg:
        f = cfg["fire"]
        fm = polygon_mask((W, H), [f["polygon"]])
        if f.get("occluders"):
            fm &= ~polygon_mask((W, H), f["occluders"])  # things standing in front of the fire
        save_mask(fm, os.path.join(args.out, "mask_fire.png"), (W // 2, H // 2))
        xs, ys = [p[0] for p in f["polygon"]], [p[1] for p in f["polygon"]]
        layers.append({"kind": "fire", "mask": "mask_fire.png",
                       "rect": [round(min(xs) / W, 5), round(min(ys) / H, 5), round((max(xs) - min(xs)) / W, 5), round((max(ys) - min(ys)) / H, 5)],
                       "baseY": round(f["base_y"] / H, 5), "intensity": f["intensity"]})
        if f.get("flame_width"):
            layers[-1]["flameWidth"] = round(f["flame_width"] / W, 5)
        if f.get("front"):
            # Flames in front of the logs: same opening, but nothing cut out.
            save_mask(polygon_mask((W, H), [f["polygon"]]), os.path.join(args.out, "mask_fire_front.png"), (W // 2, H // 2))
            layers.append({"kind": "fire", "style": "front", "mask": "mask_fire_front.png",
                           "rect": layers[-1]["rect"], "baseY": round(f["front"]["base_y"] / H, 5),
                           "intensity": f["front"]["intensity"]})
            if f["front"].get("mid_y"):
                layers[-1]["midY"] = round(f["front"]["mid_y"] / H, 5)
            if f.get("flame_width"):
                layers[-1]["flameWidth"] = round(f["flame_width"] / W, 5)

    if painted or "windows" in cfg:
        save_mask(glass, os.path.join(args.out, "mask_window.png"), (W // 2, H // 2))
        layers.append({"kind": "snow", "mask": "mask_window.png", **cfg.get("snow", {"density": 1.0, "wind": 0.15})})
        if args.export_window_mask:
            # The plate with the current glass painted green: edit it and save as the painted mask.
            guide = rgb.copy()
            guide[glass] = (0, 255, 0)
            out = os.path.join(MASKS, f"{args.scene}-window-start.png")
            os.makedirs(MASKS, exist_ok=True)
            Image.fromarray(guide).save(out)
            print(f"  wrote {os.path.relpath(out, ROOT)}: fix the green, save as {args.scene}-window.png")

    # Outdoor snow: depth layers, far to near. A layer with `polygons` is clipped to them (e.g.
    # far flakes only where the distant forest and sky show, so near trees occlude them).
    for sl in cfg.get("snow_layers", []):
        layer = {k: v for k, v in sl.items() if k not in ("name", "polygons", "holes")}
        if sl.get("polygons"):
            name = f"mask_snow_{sl['name']}.png"
            region = polygon_mask((W, H), sl["polygons"])
            if sl.get("holes"):
                region &= ~polygon_mask((W, H), sl["holes"])  # things standing in front, e.g. an animal
            m = ndimage.gaussian_filter(region.astype(np.float32), 6)
            save_mask(m, os.path.join(args.out, name), (W // 2, H // 2))
            layer["mask"] = name
        layers.append({"kind": "snow", **layer})

    if cfg.get("candles"):
        layers.append({"kind": "candles", "intensity": cfg.get("candle_intensity", 1.0),
                       "points": [[round(x / W, 5), round(y / H, 5)] for x, y in cfg["candles"]]})

    if cfg.get("twinkle_regions"):
        pts = find_lights(rgb, cfg["twinkle_regions"])
        layers.append({"kind": "twinkle", "intensity": 0.6,
                       "points": [[round(x / W, 5), round(y / H, 5), *c] for x, y, *c in pts]})
        print(f"  {len(pts)} twinkle lights")

    if cfg.get("stars"):
        st = cfg["stars"]
        pts = find_stars(rgb, st["regions"], st.get("limit", 300), st.get("exclude", ()))
        pts += [(x, y, 0.85, 0.9, 1.0, size) for x, y, size in st.get("hero", [])]
        layers.append({"kind": "twinkle", "style": "stars", "intensity": st.get("intensity", 0.8),
                       "points": [[round(x / W, 5), round(y / H, 5), *c] for x, y, *c in pts]})
        print(f"  {len(pts)} twinkling stars")

    manifest = {
        "id": args.scene, "title": cfg["title"], "subtitle": cfg["subtitle"],
        "plate": "plate.jpg", "thumbnail": "thumb.jpg", "overscan": cfg["overscan"],
        "layers": layers,
        "audio": {"music": cfg["music"], "ambience": []},
    }
    with open(os.path.join(args.out, "scene.json"), "w") as fp:
        json.dump(manifest, fp, indent=2)
    print("wrote", args.out, W, H, f"glass {glass.mean():.1%}")


if __name__ == "__main__":
    main()
