#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""gen_racer - draw the racer demo's artwork and write it as VIC-X data.

  gen_racer.py OUTDIR

Everything is drawn here from shapes, with fixed seeds, so every run writes
the same files.  The palette is laid out by hand (below), so this tool
indexes the pictures itself and uses png2vicx's tile packer; it also writes
a PNG of each picture to look at.

  racer_road.tiles/.map  the road in perspective: 4-bit 8x8 tiles, a map of
                      256x32 tiles (2048x256 pixels).  Row r (0-160) is
                      the road at depth row r, its half-width 1.5 r pixels,
                      centred on x = 512; the left 1024 pixels use palette
                      bank 1 (light stripe), the right 1024 the same tiles
                      in bank 2 (dark stripe).  The demo picks the row and
                      the copy per raster line with scroll Y and X.
  racer_sky.tiles/.map   the sky, mountains and hills: 8-bit 8x8 tiles, a
                      map of 64x32 tiles (512x256), the horizon at row 200
  racer_pal.bin       the palette, entries 16-255, for each of the four
                      stages (coast, desert, snow, dusk): 960 bytes each
  racer_fade.bin      for each stage, 16 steps from its road and sky
                      colours (entries 16-111) to the next stage's: 384
                      bytes a step
  racer_obj.bin       the roadside objects and rival cars, 4-bit sprite
                      patterns at eight sizes each (sizes below)
  racer_car.bin       the player's car: three 64x64 4-bit patterns (the
                      left half going straight, both halves turning left)
  racer_gen.inc       the sizes and where each object's patterns are, for
                      racer.s
"""

import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pngio  # noqa: E402
from png2vicx import tiles as pack_tiles, pack4  # noqa: E402
from gen_art import lerp, ramp  # noqa: E402

# ---------------------------------------------------------------- the palette
#
#  16- 31  bank 1   the road, light stripe (roles below)
#  32- 47  bank 2   the road, dark stripe
#  48- 79           sky gradient, 32 shades, top to horizon
#  80- 87           clouds
#  88- 95           far mountains
#  96-103           near hills
# 104-111           ground below the horizon
# 112-127  bank 7   the player's car
# 128-175  8-10     rival cars (one shape, three colours)
# 176-191  bank 11  plants
# 192-207  bank 12  rocks
# 208-223  bank 13  signs
# 224-239  bank 14  posts, lamps
# 240-255  bank 15  text (254 background, 255 letters)

GRASS, KERB, ASPHALT, LANE, EDGE = 1, 2, 3, 4, 5
ROAD_ROWS = 161                 # rows 0-160
HALF = 1.5                      # half-width of the asphalt, pixels a row
HORIZON = 200                   # sky picture row of the horizon

STAGES = ["coast", "desert", "snow", "dusk"]

THEMES = {
    "coast": dict(
        grass=((92, 168, 72), (70, 140, 58)), kerb=((214, 40, 40), (240, 240, 240)),
        asphalt=((112, 112, 120), (100, 100, 108)), lane=(236, 236, 236), edge=(240, 240, 240),
        sky=[(0, (30, 84, 196)), (0.6, (96, 160, 232)), (1, (200, 232, 248))],
        cloud=((168, 196, 228), (255, 255, 255)),
        far=((94, 120, 168), (176, 196, 224)), near=((46, 104, 56), (110, 160, 80)),
        ground=((84, 150, 70), (150, 190, 120))),
    "desert": dict(
        grass=((220, 180, 110), (198, 156, 92)), kerb=((230, 120, 30), (250, 240, 220)),
        asphalt=((104, 96, 96), (92, 84, 84)), lane=(250, 230, 160), edge=(250, 240, 220),
        sky=[(0, (60, 90, 170)), (0.55, (230, 170, 110)), (1, (255, 226, 150))],
        cloud=((230, 170, 130), (255, 236, 200)),
        far=((150, 80, 56), (220, 140, 90)), near=((176, 120, 70), (214, 168, 104)),
        ground=((210, 170, 104), (240, 210, 150))),
    "snow": dict(
        grass=((236, 240, 248), (204, 214, 232)), kerb=((40, 90, 200), (240, 240, 240)),
        asphalt=((96, 100, 112), (84, 88, 100)), lane=(250, 250, 250), edge=(255, 255, 255),
        sky=[(0, (100, 130, 180)), (0.6, (170, 196, 224)), (1, (226, 236, 246))],
        cloud=((190, 200, 216), (250, 252, 255)),
        far=((140, 150, 176), (250, 252, 255)), near=((40, 70, 64), (90, 120, 110)),
        ground=((214, 222, 236), (240, 244, 250))),
    "dusk": dict(
        grass=((60, 92, 70), (44, 72, 58)), kerb=((230, 60, 120), (220, 210, 230)),
        asphalt=((84, 76, 96), (72, 64, 84)), lane=(240, 220, 160), edge=(230, 220, 240),
        sky=[(0, (40, 20, 80)), (0.55, (190, 70, 120)), (1, (255, 176, 96))],
        cloud=((140, 70, 120), (255, 170, 150)),
        far=((70, 40, 90), (150, 80, 130)), near=((30, 30, 56), (64, 56, 90)),
        ground=((50, 70, 60), (120, 100, 110))),
}

# sprite banks: 15 colours each (index 1-15)
CAR_BODY = {7: ((20, 120, 150), (60, 190, 210), (170, 240, 250)),     # the player: teal
            8: ((150, 24, 24), (210, 50, 40), (250, 140, 120)),       # red
            9: ((170, 140, 20), (230, 200, 40), (255, 240, 150)),     # yellow
            10: ((150, 150, 160), (210, 210, 220), (250, 250, 255))}  # white


def car_bank(body):
    dk, md, lt = body
    return [dk, md, lt,
            (20, 20, 26), (60, 64, 76), (120, 150, 180),      # 4 tyre/black, 5 dark grey, 6 glass
            (200, 20, 20), (255, 90, 60), (255, 200, 120),    # 7-9 tail lights
            (180, 180, 190), (110, 110, 120),                 # 10 chrome, 11 grey
            (40, 30, 30), (230, 220, 200), (90, 60, 40), (255, 255, 255)]   # 12-15


PLANTS = [(30, 70, 30), (50, 110, 40), (80, 150, 50), (130, 190, 70),     # 1-4 leaf greens
          (90, 60, 34), (130, 90, 50), (170, 130, 80),                     # 5-7 trunk browns
          (40, 90, 70), (60, 130, 100), (100, 170, 130),                   # 8-10 cactus / pine
          (220, 200, 90), (240, 120, 160), (26, 40, 30), (180, 220, 120), (60, 40, 20)]
ROCKS = [(60, 56, 54), (96, 90, 86), (136, 128, 120), (176, 168, 158), (210, 204, 196),
         (110, 80, 60), (150, 110, 80), (190, 150, 110), (230, 196, 150),
         (40, 38, 40), (250, 250, 250), (200, 210, 230), (80, 100, 70), (120, 140, 90), (30, 30, 30)]
SIGNS = [(20, 20, 20), (240, 240, 240), (220, 30, 30), (250, 200, 30), (60, 60, 70),
         (140, 140, 150), (200, 200, 210), (30, 60, 160), (90, 130, 220), (140, 20, 20),
         (255, 250, 200), (120, 90, 40), (60, 160, 60), (0, 0, 0), (255, 255, 255)]
POSTS = [(40, 40, 46), (90, 90, 100), (150, 150, 160), (210, 210, 220), (255, 250, 200),
         (255, 220, 120), (250, 180, 40), (200, 100, 20), (60, 120, 200), (120, 180, 240),
         (220, 30, 30), (250, 250, 250), (30, 30, 30), (80, 60, 40), (130, 100, 70)]
TEXT_BG, TEXT_FG = (12, 14, 36), (255, 255, 255)


def road_colours(t):
    th = THEMES[t]
    light = [th["grass"][0], th["kerb"][0], th["asphalt"][0], th["lane"], th["edge"]]
    dark = [th["grass"][1], th["kerb"][1], th["asphalt"][1], th["asphalt"][1], th["edge"]]
    pad = [(0, 0, 0)] * 10
    return light + pad, dark + pad          # 15 each


def sky_colours(t):
    th = THEMES[t]
    out = ramp(th["sky"], 32)
    out += ramp([(0, th["cloud"][0]), (1, th["cloud"][1])], 8)
    out += ramp([(0, th["far"][0]), (1, th["far"][1])], 8)
    out += ramp([(0, th["near"][0]), (1, th["near"][1])], 8)
    out += ramp([(0, th["ground"][0]), (1, th["ground"][1])], 8)
    return out                              # 64: entries 48-111


def palette(t):
    """Entries 16-255 (240 x RGB) for stage t."""
    light, dark = road_colours(t)
    pal = [(0, 0, 0)] + light + [(0, 0, 0)] + dark        # 16-47
    pal += sky_colours(t)                                   # 48-111
    for bank in (7, 8, 9, 10):
        pal += [(0, 0, 0)] + car_bank(CAR_BODY[bank])
    for cols in (PLANTS, ROCKS, SIGNS, POSTS):
        pal += [(0, 0, 0)] + cols
    pal += [(0, 0, 0)] * 14 + [TEXT_BG, TEXT_FG]
    assert len(pal) == 240, len(pal)
    return pal


def pal_bytes(pal):
    return b"".join(bytes((r, g, b, 0)) for (r, g, b) in pal)


# ---------------------------------------------------------------- the road

def road_role(u, r):
    """The role of a pixel u pixels from the road's centre (|x - 511.5|) on
    row r."""
    w = HALF * r
    if w <= 0:
        return GRASS
    if u < w:
        lw = max(0.6, 0.035 * w)
        if abs(u - w / 3) < lw / 2:
            return LANE
        if 0.90 * w < u < 0.94 * w:
            return EDGE
        return ASPHALT
    if u < 1.13 * w + 0.5:
        return KERB
    return GRASS


def road():
    """Rows of palette indices (bank 1), 1024 wide, 256 rows: the road in
    rows 0-160, grass below.  Each pixel's role is that of most of its four
    sub-pixels across, so thin lines thin out evenly."""
    rows = []
    for r in range(256):
        rr = min(r, ROAD_ROWS - 1)
        row = []
        for x in range(1024):
            votes = [0] * 6
            for s in range(4):
                u = abs(x + (s + 0.5) / 4 - 512)
                votes[road_role(u, rr)] += 1
            role = max(range(6), key=lambda k: (votes[k], k == LANE or k == EDGE))
            row.append(16 + role)
        rows.append(row)
    return rows


# ---------------------------------------------------------------- the sky

def sky():
    """512x256 palette indices: gradient, clouds, far mountains, near hills,
    ground; everything repeats every 256 pixels across."""
    rnd = random.Random(11)
    W, H = 512, 256
    img = [[0] * W for _ in range(H)]
    for y in range(H):
        if y < HORIZON:
            g = 48 + min(31, int(31 * (y / (HORIZON - 1)) ** 0.8 + 0.5))
        else:
            g = 104 + min(7, (y - HORIZON) // 5)
        for x in range(W):
            img[y][x] = g

    def far_h(x):                           # far mountains, period 256
        t = 2 * math.pi * x / 256
        return 30 + 14 * math.sin(t + 0.4) + 9 * math.sin(3 * t + 1.3) + 5 * math.sin(7 * t + 2.1) \
            + 3 * math.sin(13 * t)

    def near_h(x):
        t = 2 * math.pi * x / 256
        return 12 + 5 * math.sin(2 * t + 0.7) + 3 * math.sin(5 * t + 2.0) + 2 * math.sin(11 * t + 0.3)

    for x in range(W):
        h = far_h(x)
        slope = far_h(x + 1) - far_h(x - 1)
        top = HORIZON - h
        for y in range(int(top), HORIZON):
            if y < 0:
                continue
            d = (y - top) / max(1.0, h)
            shade = 7 - int(d * 5)
            if slope < -0.5 and d < 0.5:
                shade = min(7, shade + 1)       # the lit side
            if slope > 0.5:
                shade = max(0, shade - 2)
            if d < 0.12 and h > 34:
                shade = 7                        # snow line / bright rim
            img[y][x] = 88 + max(0, min(7, shade))
        h2 = near_h(x)
        top2 = HORIZON - h2
        for y in range(int(top2), HORIZON):
            d = (y - top2) / max(1.0, h2)
            bump = ((x * 7 + y * 3) % 11 == 0)
            shade = 6 - int(d * 5) - (2 if bump else 0)
            img[y][x] = 96 + max(0, min(7, shade))

    # clouds: a few puffs of overlapping discs, repeating every 256 pixels
    for _ in range(5):
        cx, cy = rnd.randrange(256), rnd.randrange(30, 140)
        puffs = [(cx + rnd.randint(-28, 28), cy + rnd.randint(-5, 5), rnd.randint(7, 14)) for _ in range(6)]
        for (px, py, pr) in puffs:
            for y in range(py - pr, py + pr + 1):
                for xx in range(px - pr, px + pr + 1):
                    dx, dy = xx - px, (y - py) * 1.7
                    if dx * dx + dy * dy <= pr * pr and 0 <= y < HORIZON - 60:
                        lit = 1 - (dy + pr) / (2 * pr)
                        img[y][xx % 256] = img[y][xx % 256 + 256] = 80 + max(0, min(7, int(3 + lit * 5)))
    return img


# ---------------------------------------------------------------- sprites

SIZES = [64, 50, 40, 32, 24, 18, 12, 8]       # the largest dimension at each size


def box(n):
    for b in (8, 16, 32, 64):
        if n <= b:
            return b
    raise ValueError(n)


def render(shape, w, h, bw, bh):
    """A bw x bh pattern of indices 0-15: `shape(u, v)' (u 0-1 across, v 0-1
    down, over the object's w x h pixels) sampled 4 x 4 times a pixel, the
    most common index winning (0, transparent, needs half of them).  The
    object sits at the bottom of the box, centred across."""
    out = [0] * (bw * bh)
    x0 = (bw - w) // 2
    y0 = bh - h
    for py in range(h):
        for px in range(w):
            votes = {}
            for sy in range(4):
                for sx in range(4):
                    u = (px + (sx + 0.5) / 4) / w
                    v = (py + (sy + 0.5) / 4) / h
                    c = shape(u, v)
                    votes[c] = votes.get(c, 0) + 1
            clear = votes.pop(0, 0)
            if clear >= 8 or not votes:
                continue
            out[(y0 + py) * bw + x0 + px] = max(votes, key=lambda k: (votes[k], k))
    return out


def ellipse(u, v, cx, cy, rx, ry):
    return ((u - cx) / rx) ** 2 + ((v - cy) / ry) ** 2 <= 1


# Each object: (name, bank, aspect w/h, shape).  The shapes return an index
# 1-15 in the bank, or 0.

def rival(u, v):
    """A boxy hatchback from behind (body indices 1-3)."""
    if v > 0.86:                                   # tyres
        return 4 if (0.06 < u < 0.24 or 0.76 < u < 0.94) else 0
    if v < 0.06:
        return 0
    if v < 0.42:                                   # cabin
        inset = 0.16 - 0.10 * (v - 0.06) / 0.36
        if u < inset or u > 1 - inset:
            return 0
        if 0.14 < v < 0.38 and inset + 0.05 < u < 1 - inset - 0.05:
            return 6 if (u + v) % 0.25 > 0.04 else 5   # rear window, a glint
        return 2 if v < 0.12 else 1
    if u < 0.02 or u > 0.98:
        return 0
    if 0.52 < v < 0.64:                            # tail lights and plate
        if u < 0.2 or u > 0.8:
            return 7 if v > 0.56 else 8
        if 0.4 < u < 0.6:
            return 13
        return 3
    if v > 0.78:                                   # bumper
        return 5
    return 2 if v < 0.5 else 1


def player(u, v, turn=0.0):
    """The player's car: a low coupe from behind, wider than tall; `turn'
    (0-1) slews the roof and shows the right side."""
    sh = turn * 0.07 * (1 - v)                     # the roof leans into the turn
    uu = u + sh
    if v > 0.82:                                   # tyres, wide
        if 0.04 < u < 0.22 or 0.78 < u < 0.96:
            return 4 if (int(v * 40) % 3) else 5
        return 0
    if v < 0.10:
        return 0
    if v < 0.40:                                   # cabin and rear window
        inset = 0.24 - 0.12 * (v - 0.10) / 0.30
        if uu < inset or uu > 1 - inset:
            return 0
        if v < 0.15:
            return 3                               # roof highlight
        if inset + 0.05 < uu < 1 - inset - 0.05 and v < 0.36:
            return 6 if (uu - v * 0.5) % 0.3 > 0.05 else 15
        return 1
    if v < 0.44:                                   # spoiler
        return 4 if 0.06 < u < 0.94 else 0
    if u < 0.01 or u > 0.99:
        return 0
    if 0.50 < v < 0.60:                            # one wide light bar
        if 0.06 < u < 0.94:
            return 7 if (0.3 < u < 0.7) else 8
        return 2
    if 0.66 < v < 0.76 and (0.36 < u < 0.42 or 0.58 < u < 0.64):
        return 10                                  # exhausts
    if v > 0.74:
        return 5
    if turn and u > 0.86 and v < 0.74:
        return 1                                   # the side, in shade
    return 3 if v < 0.48 else 2


def tree(u, v):
    if v > 0.62:
        return 6 if 0.44 < u < 0.56 else (5 if 0.42 < u < 0.58 and v > 0.9 else 0)
    best = 0
    for (cx, cy, r, c) in ((0.5, 0.40, 0.36, 1), (0.36, 0.46, 0.2, 1), (0.64, 0.45, 0.2, 2),
                           (0.5, 0.26, 0.26, 2), (0.44, 0.2, 0.12, 3), (0.6, 0.32, 0.1, 3)):
        if ellipse(u, v, cx, cy, r, r * 0.9):
            best = c
    if best and ((u * 37 + v * 53) % 0.11 < 0.012):
        return 4
    return best


def palm(u, v):
    # a curved trunk with rings, and fronds from the top
    tx = 0.5 + 0.10 * (1 - v) ** 2
    if v > 0.28:
        if abs(u - tx) < 0.045:
            return 7 if int(v * 30) % 2 else 6
        return 0
    for k in range(7):
        a = -math.pi * (0.05 + 0.9 * k / 6)
        for s in range(14):
            t = s / 13
            fx = 0.6 + math.cos(a) * 0.46 * t
            fy = 0.26 + math.sin(a) * 0.22 * t + 0.22 * t * t
            if abs(u - fx) < 0.035 * (1 - 0.6 * t) + 0.01 and abs(v - fy) < 0.03:
                return 2 if k % 2 else 3
    if ellipse(u, v, 0.6, 0.26, 0.06, 0.05):
        return 5
    return 0


def pine(u, v):
    if v > 0.86:
        return 6 if 0.45 < u < 0.55 else 0
    for k in range(4):                              # four tiers
        top = 0.02 + k * 0.2
        bot = top + 0.34
        if top <= v <= bot:
            half = 0.12 + 0.1 * k + 0.24 * (v - top) / (bot - top)
            if abs(u - 0.5) < half:
                if v > bot - 0.05:
                    return 8
                return 9 if u < 0.5 else 8
    return 0


def cactus(u, v):
    body = abs(u - 0.5) < 0.1 and v > 0.06
    left = (abs(u - 0.26) < 0.07 and 0.26 < v < 0.6) or (0.26 < u < 0.5 and abs(v - 0.58) < 0.05)
    right = (abs(u - 0.74) < 0.07 and 0.16 < v < 0.52) or (0.5 < u < 0.74 and abs(v - 0.48) < 0.05)
    if body or left or right:
        if ellipse(u, v, 0.5, 0.07, 0.1, 0.05):
            return 12                               # a flower
        return 10 if ((u * 40) % 1) < 0.3 else 9
    return 0


def bush(u, v):
    best = 0
    for (cx, cy, r, c) in ((0.5, 0.66, 0.42, 1), (0.28, 0.72, 0.26, 2), (0.72, 0.70, 0.28, 2),
                           (0.46, 0.5, 0.22, 3), (0.62, 0.56, 0.14, 4)):
        if ellipse(u, v, cx, cy, r, r * 0.8) and v < 1:
            best = c
    if best and ((u * 31 + v * 17) % 0.13 < 0.015):
        return 12
    return best


def rock(u, v):
    # a boulder: a lumpy dome, lit from the upper left
    edge = 0.5 + 0.08 * math.sin(u * 13) + 0.05 * math.sin(u * 29 + 1)
    top = 1 - 0.95 * math.sqrt(max(0.0, 1 - ((u - 0.5) / 0.5) ** 2)) * edge * 2
    if v < top:
        return 0
    lit = (0.5 - u) * 0.8 + (top + 0.2 - v) * 0.8
    shade = 3 + int(lit * 3)
    if (u * 23 + v * 11) % 0.2 < 0.02:
        shade -= 1                                  # cracks
    return max(1, min(5, shade))


def sign(u, v):
    """A chevron board on two posts: arrows pointing left (the demo flips it
    for curves to the right)."""
    if v > 0.55:
        return 5 if (0.18 < u < 0.26 or 0.74 < u < 0.82) else 0
    if v < 0.05 or u < 0.02 or u > 0.98:
        return 0
    if v < 0.09 or v > 0.51 or u < 0.06 or u > 0.94:
        return 1                                    # white frame
    # three chevrons on red
    for k in range(3):
        cx = 0.22 + 0.28 * k
        d = abs(v - 0.3)
        if 0 <= (u - cx) - d * 0.7 < 0.1:
            return 4
    return 3


def lamp(u, v):
    """A street lamp: a post with an arm over the road side."""
    if abs(u - 0.3) < 0.035 and v > 0.08:
        return 2 if u < 0.3 else 1
    if 0.3 <= u <= 0.8 and abs(v - 0.09) < 0.025:
        return 2
    if ellipse(u, v, 0.78, 0.13, 0.1, 0.04):
        return 5
    if v > 0.96 and abs(u - 0.3) < 0.08:
        return 1
    return 0


# name, bank (the default; cars use 8-10), height/width of the object, shape
OBJECTS = [
    ("car", 8, 0.62, rival),
    ("tree", 11, 1.15, tree),
    ("palm", 11, 1.6, palm),
    ("pine", 11, 1.8, pine),
    ("cactus", 11, 1.3, cactus),
    ("bush", 11, 0.62, bush),
    ("rock", 12, 0.7, rock),
    ("sign", 13, 0.9, sign),
    ("lamp", 14, 2.2, lamp),
]


def object_frames(shape, aspect):
    """The eight sizes: (w, h, bw, bh, pattern bytes)."""
    out = []
    for s in SIZES:
        if aspect >= 1:
            h, w = s, max(2, round(s / aspect))
        else:
            w, h = s, max(2, round(s * aspect))
        bw, bh = box(w), box(h)
        px = render(shape, w, h, bw, bh)
        out.append((w, h, bw, bh, pack4(px, 0)))
    return out


def car_halves(turn):
    """The player's car at 112x46, in two 64x64 halves (bottom rows)."""
    w, h = 112, 46
    full = render(lambda u, v: player(u, v, turn), w, h, 128, 64)
    left = [full[y * 128 + x] for y in range(64) for x in range(64)]
    right = [full[y * 128 + 64 + x] for y in range(64) for x in range(64)]
    return left, right


# ---------------------------------------------------------------- output

def bank_rgb(pal, bank, idx):
    return pal[bank * 16 + idx - 16] if idx else (255, 0, 255)


def save_png(path, img, pal_of):
    rows = [[(*pal_of(v), 255) if v else (0, 0, 0, 0) for v in row] for row in img]
    pngio.write(path, len(img[0]), len(img), rows)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "."
    os.makedirs(out, exist_ok=True)
    pals = [palette(t) for t in STAGES]
    p0 = pals[0]

    def rgb(i):
        return p0[i - 16] if i >= 16 else (0, 0, 0)

    # the road: bank-1 tiles, then the map twice across (bank 1, then 2)
    rimg = road()
    tb, mb, n, mw, mh = pack_tiles(rimg, 1024, 256, 8, True, 1)
    assert (mw, mh) == (128, 32), (mw, mh)
    rows = []
    for ty in range(32):
        a = mb[ty * 256:(ty + 1) * 256]
        b = bytearray(a)
        for i in range(1, 256, 2):
            if a[i - 1] or a[i]:
                b[i] = (a[i] & 0x0F) | (2 << 4)        # the same tile in bank 2
        rows.append(bytes(a) + bytes(b))
    open(os.path.join(out, "racer_road.tiles"), "wb").write(tb)
    open(os.path.join(out, "racer_road.map"), "wb").write(b"".join(rows))
    dark = [[v + 16 for v in row] for row in rimg]
    save_png(os.path.join(out, "racer_road.png"), [a + b for a, b in zip(rimg, dark)][:ROAD_ROWS], rgb)
    print(f"road: {n} tiles ({len(tb)} bytes)")

    simg = sky()
    tb, mb, n, mw, mh = pack_tiles(simg, 512, 256, 8, False, 0)
    assert (mw, mh) == (64, 32)
    open(os.path.join(out, "racer_sky.tiles"), "wb").write(tb)
    open(os.path.join(out, "racer_sky.map"), "wb").write(mb)
    save_png(os.path.join(out, "racer_sky.png"), simg, rgb)
    print(f"sky: {n} tiles ({len(tb)} bytes)")

    open(os.path.join(out, "racer_pal.bin"), "wb").write(b"".join(pal_bytes(p) for p in pals))
    fade = bytearray()
    for t in range(4):
        a, b = pals[t][:96], pals[(t + 1) % 4][:96]
        for k in range(16):
            fade += pal_bytes([lerp(ca, cb, k / 15) for ca, cb in zip(a, b)])
    open(os.path.join(out, "racer_fade.bin"), "wb").write(fade)

    # objects: eight sizes each, every pattern on a 32-byte boundary
    obj = bytearray()
    inc = ["; racer_gen.inc - written by tools/gen_racer.py", "",
           f"NOBJTYPES = {len(OBJECTS)}", f"NSIZES = {len(SIZES)}"]
    offs, codes, ws, hs = [], [], [], []
    sheet = []
    for name, bank, aspect, shape in OBJECTS:
        inc.append(f"OT_{name.upper():<7}= {len(offs) // len(SIZES)}")
        frames = object_frames(shape, aspect)
        for (w, h, bw, bh, data) in frames:
            offs.append(len(obj))
            codes.append({8: 0, 16: 1, 32: 2, 64: 3}[bw] << 2 | {8: 0, 16: 1, 32: 2, 64: 3}[bh] << 4)
            ws.append(bw)
            hs.append(bh)
            obj += data
        big = frames[0]
        pix = []
        for y in range(big[3]):
            pix.append([(v >> 4, v & 15) for v in big[4][y * big[2] // 2:(y + 1) * big[2] // 2]])
        sheet.append((bank, big[2], big[3], [c for row in pix for pair in row for c in pair]))
    open(os.path.join(out, "racer_obj.bin"), "wb").write(obj)
    inc.append("ot_bank: .byte " + ", ".join(str(b) for (_, b, _, _) in OBJECTS))
    inc.append("; per type and size (type * NSIZES + size): offset in OBJ, box code, box w, h, bytes")
    inc.append("os_xl:   .byte " + ", ".join(f"${o & 255:02X}" for o in offs))
    inc.append("os_xm:   .byte " + ", ".join(f"${(o >> 8) & 255:02X}" for o in offs))
    inc.append("os_xh:   .byte " + ", ".join(f"${o >> 16:02X}" for o in offs))
    inc.append("os_code: .byte " + ", ".join(f"${c:02X}" for c in codes))
    inc.append("os_w:    .byte " + ", ".join(str(v) for v in ws))
    inc.append("os_h:    .byte " + ", ".join(str(v) for v in hs))
    inc.append("os_ll:   .byte " + ", ".join(f"${(w * h // 2) & 255:02X}" for w, h in zip(ws, hs)))
    inc.append("os_lh:   .byte " + ", ".join(f"${(w * h // 2) >> 8:02X}" for w, h in zip(ws, hs)))
    inc.append("sizes:   .byte " + ", ".join(str(s) for s in SIZES))
    open(os.path.join(out, "racer_gen.inc"), "w", newline="\n").write("\n".join(inc) + "\n")
    print(f"objects: {len(OBJECTS)} kinds, {len(obj)} bytes")

    # a sheet of the largest sizes, to look at
    sw = sum(b[1] for b in sheet) + 4 * len(sheet)
    img = [[0] * sw for _ in range(64)]
    x = 0
    for (bank, bw, bh, px) in sheet:
        for y in range(bh):
            for xx in range(bw):
                v = px[y * bw + xx]
                img[64 - bh + y][x + xx] = bank * 16 + v if v else 0
        x += bw + 4
    save_png(os.path.join(out, "racer_obj.png"), img, rgb)

    car = bytearray()
    l0, _ = car_halves(0.0)
    l1, r1 = car_halves(1.0)
    for half in (l0, l1, r1):
        car += pack4(half, 7)
    open(os.path.join(out, "racer_car.bin"), "wb").write(car)
    cimg = [[(112 + v if v else 0) for v in (l1[y * 64:(y + 1) * 64] + r1[y * 64:(y + 1) * 64])] +
            [0] * 8 + [(112 + v if v else 0) for v in (l0[y * 64:(y + 1) * 64] + l0[y * 64:(y + 1) * 64][::-1])]
            for y in range(64)]
    save_png(os.path.join(out, "racer_car.png"), cimg, rgb)


if __name__ == "__main__":
    main()
