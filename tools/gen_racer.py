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
                      patterns at eight sizes each (sizes below), shaded,
                      the larger ones with an outline (index 1 of each
                      bank), each kind at its own scale
  racer_car.bin       the player's car: three 64x64 4-bit patterns (the
                      left half going straight, both halves turning left)
  racer_spin.bin      the player's car turned for its spin: frames 1-8
                      (22.5 degrees each), a left and a right 64x64 4-bit
                      pattern each, from src/art/racer_spin (racer_spin.py)
  racer_panel.bin     the menu's panel, 192x128 in the car's bank, the title
                      (RACER) drawn on it: six 64x64 4-bit patterns, the top
                      row left to right, then the bottom row (the menu's
                      lines are blitted onto it at run time)
  racer_panel2.bin    the same panel without the title (the INFORMATION pages)
  racer_wx.bin        the weather's drops: four rain 16x32, four snow 16x16
  racer_bolt.bin      lightning's bolt, 16x64 4-bit
  racer_shadow.bin    the car's shadow in a jump, 64x8 8-bit
  racer_wet.bin       the road's colours (16-47) wet and snowy, by stage
  racer_flash.bin     lightning: the night stage's colours 16-111 lit up
  racer_gen.inc       the sizes and where each object's patterns are, for
                      racer.s
"""

import math
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)                                       # racer_spin
sys.path.insert(0, os.path.join(HERE, "..", "kit", "vicxkit"))  # the kit's tools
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
    "dusk": dict(                                   # (now a stormy night)
        grass=((26, 46, 40), (18, 36, 32)), kerb=((160, 40, 80), (150, 150, 170)),
        asphalt=((52, 52, 64), (44, 44, 56)), lane=(210, 200, 130), edge=(200, 200, 220),
        sky=[(0, (6, 8, 26)), (0.6, (18, 24, 62)), (1, (44, 50, 96))],
        cloud=((34, 38, 66), (76, 80, 118)),
        far=((22, 24, 48), (48, 50, 86)), near=((12, 16, 26), (28, 34, 48)),
        ground=((22, 36, 32), (44, 56, 64))),
}

# sprite banks: 15 colours each (index 1-15); index 1 is every bank's outline
CAR_BODY = {7: ((16, 104, 136), (40, 168, 196), (120, 222, 236)),     # the player: teal
            8: ((140, 22, 28), (208, 44, 40), (246, 120, 96)),        # red
            9: ((168, 126, 16), (232, 192, 36), (255, 234, 130)),     # yellow
            10: ((132, 136, 152), (198, 202, 216), (240, 242, 250))}  # white

# a car bank's indices
O, B0, B1, B2, B3, B4, TYRE, GREY, GLD, GLL, RED, REDL, AMB, CHR, WHT = range(1, 16)


def car_bank(body):
    dk, md, lt = body
    return [(14, 14, 20),                                      # 1 outline
            lerp(dk, (8, 8, 20), 0.45), dk, md, lt,            # 2-5 body, dark to light
            lerp(lt, (255, 255, 255), 0.6),                    # 6 its shine
            (38, 38, 48), (92, 96, 112),                       # 7 tyre, 8 grey
            (40, 62, 100), (124, 170, 210),                    # 9-10 glass
            (200, 24, 30), (255, 110, 70), (255, 196, 70),     # 11-12 tail lights, 13 amber
            (204, 208, 220), (255, 255, 255)]                  # 14 chrome, 15 white


PLANTS = [(22, 46, 30),                                                     # 1 outline
          (30, 78, 36), (48, 116, 42), (84, 156, 52), (138, 198, 76),       # 2-5 leaf greens
          (72, 46, 28), (116, 78, 44), (164, 122, 74),                      # 6-8 trunk browns
          (24, 74, 60), (42, 112, 84), (86, 160, 118),                      # 9-11 pine / cactus
          (198, 232, 124), (244, 120, 170),                                 # 12 leaf shine, 13 flower
          (184, 202, 232), (250, 252, 255)]                                 # 14-15 snow
ROCKS = [(34, 30, 34),                                                      # 1 outline
         (72, 64, 64), (106, 96, 92), (142, 132, 124), (180, 170, 158), (216, 208, 198),
         (110, 80, 60), (150, 110, 80), (190, 150, 110), (230, 196, 150),
         (250, 250, 250), (200, 210, 230), (80, 100, 70), (120, 140, 90), (30, 30, 30)]
SIGNS = [(16, 16, 22), (244, 244, 244), (216, 36, 36), (252, 206, 40), (150, 20, 28),
         (58, 60, 72), (118, 122, 136), (186, 190, 204), (228, 150, 24), (198, 202, 214),
         (255, 250, 200), (120, 90, 40), (60, 160, 60), (0, 0, 0), (255, 255, 255)]
POSTS = [(40, 44, 58), (74, 80, 96), (116, 122, 138), (186, 192, 206), (255, 252, 222),
         (255, 224, 128), (250, 178, 52), (200, 100, 20), (60, 120, 200), (120, 180, 240),
         (220, 30, 30), (250, 250, 250), (30, 30, 30), (80, 60, 40), (130, 100, 70)]
TEXT_BG, TEXT_FG = (12, 14, 36), (255, 255, 255)


# The stripes fade toward the horizon: on rows FADE_ROWS[k] and up the grass,
# kerb and asphalt of the light and the dark copy are FADE[k] of the way
# apart (both from their middle), indices 6 + 3 k on; the far lane is 15.
FADE_ROWS = (80, 56, 36)
FADE = (0.6, 0.35, 0.12)


def road_colours(t):
    th = THEMES[t]
    light = [th["grass"][0], th["kerb"][0], th["asphalt"][0], th["lane"], th["edge"]]
    dark = [th["grass"][1], th["kerb"][1], th["asphalt"][1], th["asphalt"][1], th["edge"]]
    for f in FADE:
        for k in range(3):
            mid = lerp(light[k], dark[k], 0.5)
            light.append(lerp(mid, light[k], f))
            dark.append(lerp(mid, dark[k], f))
    light.append(th["lane"])
    dark.append(lerp(th["asphalt"][1], th["lane"], 0.5))
    assert len(light) == len(dark) == 15
    return light, dark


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
    # bank 15: the ghost, the player's own car paled (indices 1-13; 14 and
    # 15 are the text's, which its trim and plate take) and the text
    pal += [(0, 0, 0)] + [lerp(c, (200, 240, 255), 0.55) for c in car_bank(CAR_BODY[7])[:13]]
    pal += [TEXT_BG, TEXT_FG]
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
            lvl = sum(1 for fr in FADE_ROWS if rr < fr)
            if lvl and role in (GRASS, KERB, ASPHALT):
                role = 6 + 3 * (lvl - 1) + role - GRASS
            elif lvl and role == LANE:
                role = 15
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

SIZES = [64, 50, 40, 32, 24, 18, 12, 8]       # the box an object is fitted in at each size
OUTLINE_FROM = 32                             # sizes from this one up get an outline


def box(n):
    for b in (8, 16, 32, 64):
        if n <= b:
            return b
    raise ValueError(n)


def render(shape, w, h, bw, bh, outline=False, need=9):
    """A bw x bh pattern of indices 0-15: `shape(u, v)' (u 0-1 across, v 0-1
    down, over the object's pixels) sampled 4 x 4 times a pixel, the most
    common index winning (a pixel is drawn where `need' of the 16 samples
    are: fewer at small sizes, where a post would break up).  The object
    sits at the bottom of the box, centred across, on w x h pixels; with
    `outline' it is drawn a pixel smaller at the left, right and top, and
    the clear pixels next to it take index 1."""
    out = [0] * (bw * bh)
    x0 = (bw - w) // 2
    y0 = bh - h
    if outline:
        x0, y0, w, h = x0 + 1, y0 + 1, w - 2, h - 1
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
            if clear > 16 - need:
                continue
            out[(y0 + py) * bw + x0 + px] = max(votes, key=lambda k: (votes[k], k))
    if outline:
        src = list(out)
        for y in range(bh):
            for x in range(bw):
                if src[y * bw + x]:
                    continue
                for (dx, dy) in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    xx, yy = x + dx, y + dy
                    if 0 <= xx < bw and 0 <= yy < bh and src[yy * bw + xx]:
                        out[y * bw + x] = 1
                        break
    return out


def ellipse(u, v, cx, cy, rx, ry):
    return ((u - cx) / rx) ** 2 + ((v - cy) / ry) ** 2 <= 1


def noise(i, j, seed=0):
    """0-1, fixed for a lattice point."""
    n = (i * 73856093) ^ (j * 19349663) ^ (seed * 83492791)
    n = ((n ^ (n >> 13)) * 1274126177) & 0xFFFFFFFF
    return ((n ^ (n >> 16)) & 0xFFFF) / 65535.0


def pick(cols, t):
    """One of cols (dark to light) for a light level t, 0-1."""
    return cols[max(0, min(len(cols) - 1, int(t * len(cols))))]


def lumps(u, v, blobs, asp, cols, cell, seed):
    """Foliage: round blobs (cx, cy, r in widths, lift), the later ones in
    front, each lit from the upper left like a ball, with a leafy grain of
    `cell' steps across.  asp is the object's height / width."""
    hit = None
    for (cx, cy, r, lift) in blobs:
        dx, dy = (u - cx) / r, (v - cy) * asp / r
        if dx * dx + dy * dy <= 1:
            hit = (dx, dy, lift)
    if hit is None:
        return 0
    dx, dy, lift = hit
    lit = 0.5 - 0.30 * dx - 0.42 * dy + lift
    lit += (noise(int(u * cell), int(v * cell * asp), seed) - 0.5) * 0.34
    return pick(cols, lit)


def capsule(u, v, ax, ay, bx, by, asp):
    """(distance, offset across) from the segment a-b, in widths."""
    px, py = u - ax, (v - ay) * asp
    qx, qy = bx - ax, (by - ay) * asp
    t = max(0.0, min(1.0, (px * qx + py * qy) / (qx * qx + qy * qy)))
    dx, dy = px - t * qx, py - t * qy
    return math.hypot(dx, dy), dx


# Each object: (name, bank, height / width, scale, shape).  The shapes
# return an index 1-15 in the bank, or 0.  Cars are lit from above (the
# player's car is drawn in halves and mirrored), the rest from the upper
# left.

def light_cluster(c, v, c0, c1, v0, v1, inner):
    """A tail light between c0 and c1 from the centre line, rows v0-v1, in
    a dark frame; `inner' is the width of the white reversing light."""
    if not (c0 <= c <= c1 and v0 <= v <= v1):
        return 0
    e = 0.014
    if c < c0 + e or c > c1 - e or v < v0 + 0.02 or v > v1 - 0.02:
        return O
    if c < c0 + e + inner:
        return WHT
    if c > c1 - e - 0.045:
        return AMB
    return REDL if v < v0 + 0.42 * (v1 - v0) else RED


def plate(c, v, cw, v0, v1):
    if c < cw and v0 <= v <= v1:
        if c < cw - 0.02 and v0 + 0.03 < v < v1 - 0.03 and int(c * 60) % 2:
            return GREY
        return WHT
    return 0


def rival(u, v):
    """A small hatchback from behind (body indices 2-6)."""
    c = abs(u - 0.5)
    if v >= 0.82:                                   # tyres, the shade under it
        tu = abs(c - 0.345)
        if tu < 0.105 and not (v > 0.94 and tu > 0.07):
            return O if ((c - 0.24) * 19) % 1 < 0.28 or v < 0.85 else TYRE
        if c < 0.36 and v < 0.90:
            return O
        return 0
    if v < 0.02:
        return 0
    if v < 0.42:                                    # the cabin
        hw = 0.30 + 0.115 * ((v - 0.02) / 0.40) ** 0.7
        if v < 0.09:
            hw -= 0.06 * (1 - (v - 0.02) / 0.07) ** 2
        if c > hw:
            return 0
        if v < 0.055:
            return B4
        if v < 0.10:
            return B3
        if 0.135 < v < 0.365 and c < hw - 0.05:     # the rear window
            if abs((v - 0.345) + (u - 0.47) * 0.5) < 0.012 and 0.47 < u < 0.66:
                return O                            # a wiper
            s = u + v * 0.55
            if 0.47 < s < 0.50:
                return WHT
            if 0.52 < s < 0.535 or v < 0.19:
                return GLL
            return GLD
        if 0.115 < v < 0.385 and c < hw - 0.03:
            return O                                # the window's seal
        return B1 if c > hw - 0.022 else B2
    hw = 0.465 + 0.02 * math.sin(math.pi * (v - 0.42) / 0.40)
    if v > 0.77:
        hw -= 0.03 * ((v - 0.77) / 0.05) ** 2
    if c > hw:
        return 0
    if 0.775 < v and 0.655 < u < 0.74:              # the exhaust
        return CHR if v < 0.80 else O
    if v >= 0.70:                                   # the bumper, dark plastic
        if v < 0.725:
            return GREY
        return O if (v > 0.775 or c > hw - 0.02) else TYRE
    k = light_cluster(c, v, 0.25, 0.445, 0.475, 0.635, 0.03)
    if k:
        return k
    k = plate(c, v, 0.115, 0.535, 0.635)
    if k:
        return k
    if 0.485 < v < 0.505 and c < 0.14:              # the hatch's handle
        return B0
    if v < 0.44:
        return B4
    if v < 0.465:
        return B3
    if c > hw - 0.022:
        return B0
    if v > 0.665:
        return B3                                   # the bumper's ledge
    return B2 if v < 0.60 else B1


def truck(u, v):
    """A box truck from behind: the cargo box's two doors (lock bars,
    hinges, a stripe), the bumper with its lights, mud flaps, twin wheels
    (body indices 2-6)."""
    c = abs(u - 0.5)
    if v >= 0.88:                                   # twin wheels, the shade under it
        tu = abs(c - 0.33)
        if tu < 0.12 and not (v > 0.96 and tu > 0.09):
            return O if v < 0.90 or tu < 0.008 else TYRE
        if c < 0.42 and v < 0.92:
            return O
        return 0
    if v < 0.02:
        return 0
    if v >= 0.78:                                   # the bumper
        if c > 0.47:
            return 0
        if v >= 0.845 and 0.27 < c < 0.40:
            return O                                # a mud flap
        if v < 0.795 or c > 0.455:
            return O
        if 0.31 < c < 0.45 and v < 0.84:            # the lights
            return RED if c < 0.40 else AMB
        k = plate(c, v, 0.08, 0.80, 0.86)
        if k:
            return k
        return GREY if v < 0.83 else TYRE
    hw = 0.48                                       # the cargo box
    if c > hw:
        return 0
    if c > hw - 0.02 or v < 0.04:
        return O
    if v < 0.075:                                   # the roof's lip, marker lights
        return AMB if hw - 0.09 < c < hw - 0.03 else B4
    if v > 0.75:
        return B0                                   # the sill
    if c < 0.008:
        return O                                    # the doors' seam
    if c > hw - 0.06 and any(abs(v - h) < 0.025 for h in (0.17, 0.43, 0.67)):
        return CHR                                  # hinges
    if any(abs(c - b) < 0.013 for b in (0.10, 0.30)) and 0.09 < v < 0.73:
        return CHR                                  # lock bars
    if abs(v - 0.46) < 0.03 and 0.03 < c < 0.085:
        return GREY                                 # the handles
    if 0.53 < v < 0.59:
        return WHT if v < 0.56 else B4              # a stripe
    if c > hw - 0.04 or v < 0.09:
        return B1
    return B3 if v < 0.32 else B2


def player(u, v, turn=0.0):
    """The player's car: a low, wide coupe from behind.  `turn' (0-1) is
    the car turning left, a little: the cabin a pixel to the left, a
    sliver of the right flank."""
    shift = 0.0
    if turn:
        if u > 0.966 and v > 0.41:                  # a sliver of the flank, its tyre
            f = (u - 0.966) / 0.034
            if v < 0.80:
                if f > 0.85 - 0.3 * abs(v - 0.60) / 0.2:
                    return 0
                return B2 if v < 0.45 else (B0 if v > 0.70 else B1)
            if v < 0.97 and f < 0.7 and not (v > 0.93 and f > 0.4):
                return O if v < 0.83 else TYRE
            return 0
        u = u / 0.968
        shift = 0.012 * turn                        # the cabin a pixel into the turn
    c = abs(u - 0.5)
    if v >= 0.80:                                   # tyres, valance, shade
        tu = abs(c - 0.40)
        if tu < 0.088 and v < 0.99 and not (v > 0.93 and tu > 0.06):
            return O if ((c - 0.312) * 27) % 1 < 0.26 or v < 0.83 else TYRE
        if c < 0.33 and v < 0.87:
            return O if ((c * 22) % 1 < 0.22 and c > 0.05) else GREY
        if c < 0.42 and v < 0.93:
            return O
        return 0
    if v < 0.02:
        return 0
    if v < 0.36:                                    # the cabin
        cu = u + shift
        cc = abs(cu - 0.5)
        hw = 0.19 + 0.14 * ((v - 0.02) / 0.34) ** 0.8
        if v < 0.08:
            hw -= 0.045 * (1 - (v - 0.02) / 0.06) ** 2
        if cc > hw:
            return 0
        if v < 0.05:
            return B4
        if v < 0.085:
            return B3
        if 0.115 < v < 0.315 and cc < hw - 0.04:    # the rear window
            if ellipse(cc, v, 0.115, 0.315, 0.036, 0.075):
                return O                            # the seats' headrests
            s = cc - v * 0.45
            if 0.085 < s < 0.10:
                return WHT
            if 0.10 <= s < 0.118 or v < 0.165:
                return GLL
            return GLD
        if 0.095 < v < 0.335 and cc < hw - 0.026:
            return O                                # the window's seal
        return B1 if cc > hw - 0.016 else B2
    if v < 0.44:                                    # the deck and its spoiler
        hw = 0.455 + 0.028 * (v - 0.36) / 0.08
        if c > hw:
            return 0
        if c > hw - 0.016:
            return B1
        if v < 0.385:
            return B4
        return B3 if v < 0.415 else B0
    hw = 0.485 + 0.013 * math.sin(math.pi * (v - 0.44) / 0.36)
    if v > 0.755:
        hw -= 0.025 * ((v - 0.755) / 0.045) ** 2
    if c > hw:
        return 0
    k = light_cluster(c, v, 0.165, 0.45, 0.485, 0.625, 0.035)
    if k:
        return k
    if c < 0.15 and 0.485 <= v <= 0.625:            # the panel between the lights
        return plate(c, v, 0.075, 0.51, 0.60) or B0
    dx, dy = (c - 0.21) * 112, (v - 0.735) * 46     # an exhaust each side
    r = math.hypot(dx, dy)
    if r < 3.4:
        return O if r < 1.9 else CHR
    if c > hw - 0.016:
        return B0
    if v < 0.465:
        return B3
    if v < 0.64:
        return B2
    if v < 0.665:
        return B3                                   # the bumper's ledge
    return B1 if v < 0.75 else B0


LEAF = [2, 2, 3, 3, 4, 4, 5]
TRUNK = [6, 7, 8]
NEEDLE = [9, 10, 11]


def trunk(u, cx, hw):
    """A round trunk about cx: light at the left."""
    d = (u - cx) / hw
    if abs(d) > 1:
        return 0
    return 8 if d < -0.35 else (7 if d < 0.4 else 6)


def tree(u, v):
    """A broad tree: a crown of leafy balls on a short trunk."""
    asp = 1.15
    k = lumps(u, v, ((0.50, 0.37, 0.37, -0.02), (0.25, 0.45, 0.23, -0.08), (0.75, 0.46, 0.23, -0.16),
                     (0.38, 0.22, 0.24, 0.10), (0.63, 0.25, 0.21, 0.0), (0.33, 0.52, 0.17, -0.02),
                     (0.56, 0.50, 0.22, -0.08)), asp, LEAF, 22, 3)
    if k:
        return k
    if v > 0.55:
        hw = 0.055 + 0.05 * max(0.0, v - 0.86) / 0.14
        k = trunk(u, 0.5, hw)
        if k and v < 0.74:
            return 6                                # in the crown's shade
        return k
    return 0


def palm(u, v):
    """A palm: a leaning, ringed trunk and a crown of drooping fronds."""
    asp = 1.6
    y = v * asp
    cx, cy = 0.52, 0.30                             # the crown's centre (y in widths)
    best = 0
    # (the tip from the centre, its arch, front): back fronds first
    for (ex, ey, arch, front) in ((-0.14, -0.24, 0.03, 0), (0.14, -0.25, 0.03, 0),
                                  (-0.40, -0.08, 0.10, 0), (0.38, -0.08, 0.10, 0),
                                  (-0.50, 0.14, 0.12, 1), (0.46, 0.14, 0.12, 1),
                                  (-0.30, 0.34, 0.06, 1), (0.28, 0.34, 0.06, 1)):
        near, nt, below = 9.0, 0.0, False
        for s in range(25):
            t = s / 24
            fx = cx + ex * t
            fy = cy + ey * t * t - arch * math.sin(math.pi * t) * (1 - 0.3 * t)
            d = math.hypot(u - fx, y - fy)
            if d < near:
                near, nt, below = d, t, y > fy
        spine = 0.014 + 0.014 * (1 - nt)
        blade = 0.075 * math.sin(math.pi * min(1.0, nt * 1.05 + 0.08)) ** 0.6
        if near < spine:
            best = 5 if front else 4
        elif near < blade and (nt * 13 + (0.5 if below else 0)) % 1 < 0.72:
            if front:
                best = 3 if below else 4
            else:
                best = 2 if below else 3
    if best:
        return best
    if math.hypot(u - cx + 0.045, y - cy - 0.045) < 0.045 or math.hypot(u - cx - 0.05, y - cy - 0.05) < 0.042:
        return 6                                    # coconuts
    if y > cy:
        tx = 0.44 + (cx - 0.44) * ((1 - v) / (1 - cy / asp)) ** 1.6
        hw = 0.042 + 0.022 * v + (0.04 * (v - 0.93) / 0.07 if v > 0.93 else 0)
        k = trunk(u, tx, hw)
        if k and int(v * 26) % 2 == 0:
            k = max(6, k - 1)                       # rings
        return k
    return 0


def pine(u, v):
    """A fir in snow: five tiers, the upper ones over the lower."""
    for k in range(5):
        top = 0.015 + k * 0.158
        bot = top + 0.285
        half = 0.15 + 0.082 * k
        if top <= v <= bot:
            tv = (v - top) / (bot - top)
            w = half * (0.10 + 0.90 * tv)
            c = abs(u - 0.5)
            w -= 0.03 * abs(math.sin(u * 46)) * tv          # a ragged edge
            sag = bot - 0.035 * (1 - abs(math.sin(u * 23))) - 0.04 * (1 - c / half)
            if c < w and v < sag:
                e = w - c
                if tv < 0.72 and e < 0.035 + 0.05 * tv or (k == 0 and tv < 0.30):
                    return 15 if u < 0.5 + 0.03 else 14     # snow on the boughs
                if v > sag - 0.035:
                    return 9                                # the tier's underside
                if (noise(int(u * 30), int(v * 54), 5) > 0.82):
                    return 9 if u < 0.5 else 1
                return 11 if u < 0.5 - 0.35 * w else (10 if u < 0.5 + 0.25 * w else 9)
    if v > 0.86:
        return trunk(u, 0.5, 0.065)
    return 0


def cactus(u, v):
    """A tall cactus with two arms, ribbed, a flower on top."""
    asp = 1.4
    best = None
    for (ax, ay, bx, by, r) in ((0.5, 0.14, 0.5, 1.1, 0.125),
                                (0.17, 0.36, 0.17, 0.60, 0.085), (0.17, 0.60, 0.5, 0.60, 0.085),
                                (0.83, 0.22, 0.83, 0.47, 0.085), (0.83, 0.47, 0.5, 0.47, 0.085)):
        d, dx = capsule(u, v, ax, ay, bx, by, asp)
        if d <= r and (best is None or d / r < best[0]):
            best = (d / r, dx / r, ay == by)
    if best is None:
        if ellipse(u, v, 0.5, 0.045, 0.085, 0.04) or ellipse(u, v, 0.83, 0.135, 0.06, 0.03):
            return 13                               # flowers
        return 0
    _, t, level = best
    if level:                                       # an arm's elbow: lit on top
        d, _ = capsule(u, v - 0.02, 0.17, 0.60, 0.5, 0.60, asp)
        d2, _ = capsule(u, v - 0.02, 0.83, 0.47, 0.5, 0.47, asp)
        return 10 if min(d, d2) < 0.05 else 9
    if abs((t * 2.2 + 0.5) % 1 - 0.5) < 0.12 and abs(t) > 0.15:
        return 9                                    # ribs
    return 11 if t < -0.3 else (10 if t < 0.45 else 9)


def bush(u, v):
    asp = 0.62
    k = lumps(u, v, ((0.50, 0.64, 0.40, -0.04), (0.22, 0.74, 0.22, -0.06), (0.78, 0.72, 0.23, -0.14),
                     (0.38, 0.46, 0.24, 0.10), (0.64, 0.50, 0.21, 0.0)), asp, LEAF, 13, 9)
    if k and v > 0.9:
        return 2
    if k and noise(int(u * 11), int(v * 7), 2) > 0.94:
        return 13                                   # blossom
    return k


def superellipse(u, v, cx, cy, rx, ry, n=2.6):
    return abs((u - cx) / rx) ** n + abs((v - cy) / ry) ** n


def rock(u, v):
    """Two boulders, cut in flat faces: light on top, dark at the right."""
    hit = None
    for (cx, cy, rx, ry, lift) in ((0.74, 0.74, 0.25, 0.30, -0.10), (0.40, 0.56, 0.39, 0.50, 0.0)):
        if superellipse(u, v, cx, cy, rx, ry) <= 1 and v < 1:
            hit = ((u - cx) / rx, (v - cy) / ry, lift)
    if hit is None:
        return 0
    dx, dy, lift = hit
    # faces: the top, the front, the right side
    if dy < -0.30 - 0.35 * dx:
        lit = 0.86 - 0.10 * dx
    elif dx > 0.30 + 0.25 * dy:
        lit = 0.22 - 0.2 * dy
    else:
        lit = 0.52 - 0.22 * dy - 0.12 * dx
    lit += lift + (noise(int(u * 9), int(v * 7), 4) - 0.5) * 0.14
    return pick([2, 3, 4, 5, 6], lit)


def sign(u, v):
    """A chevron board on two posts: arrows pointing left (the demo flips it
    for curves to the right)."""
    if v > 0.60:
        for cx in (0.2, 0.8):
            d = (u - cx) / 0.05
            if abs(d) <= 1:
                return 8 if d < -0.3 else (7 if d < 0.4 else 6)
        return 0
    if v < 0.02:
        return 0
    # rounded corners
    ex, ey = min(u, 1 - u), min(v - 0.02, 0.60 - v)
    if ex < 0.05 and ey < 0.05 and math.hypot(0.05 - ex, 0.05 - ey) > 0.05:
        return 0
    if ex < 0.022 or ey < 0.022:
        return 1                                    # the board's edge
    if ex < 0.07 or ey < 0.07:
        return 2 if v < 0.5 else 10                 # white frame
    for k in range(3):                              # three chevrons on red
        cx = 0.17 + 0.265 * k
        d = abs(v - 0.31)
        s = (u - cx) - d * 0.62
        if 0 <= s < 0.125:
            return 4 if v < 0.31 else 9
    return 3 if v < 0.40 else 5


def lamp(u, v):
    """A street lamp: a tapered post, an arm reaching to the left (over
    the road: the demo mirrors it on the left side)."""
    asp = 2.2
    px = 0.74
    if v > 0.05:
        hw = 0.07 + 0.035 * v + (0.08 if v > 0.95 else 0.04 if v > 0.90 else 0)
        d = (u - px) / hw
        if abs(d) <= 1:
            return 4 if d < -0.3 else (3 if d < 0.4 else 2)
    # the arm: a quarter turn out of the post, then level
    d, _ = capsule(u, v, 0.30, 0.03, 0.62, 0.03, asp)
    d2, _ = capsule(u, v, 0.62, 0.03, px, 0.075, asp)
    if min(d, d2) < 0.045:
        return 4 if v < 0.03 else 3
    if ellipse(u, v, 0.22, 0.036, 0.22, 0.022):
        return 2 if v > 0.03 else 3                 # the lamp's hood
    if ellipse(u, v, 0.22, 0.058, 0.17, 0.02) and v > 0.05:
        return 5 if abs(u - 0.22) < 0.09 else 6     # the light
    return 0


def blob(u, v, cx, cy, rx, ry, seed):
    """Inside a ragged patch: its edge wanders with the angle (a few sine
    lobes), so it is no ellipse; also how far in (0 the edge, 1 the middle)."""
    dx, dy = (u - cx) / rx, (v - cy) / ry
    r = math.hypot(dx, dy)
    a = math.atan2(dy, dx)
    edge = (0.78 + 0.13 * math.sin(3 * a + seed) + 0.08 * math.sin(5 * a + 2.3 * seed)
            + 0.05 * math.sin(11 * a + 0.7 * seed))
    return r < edge, 1 - r / edge


def ice(u, v):
    """A patch of ice lying on the road: ragged, a little patch beside it,
    pale blue with white cracks and a darker rim."""
    for cx, cy, rx, ry, seed in ((0.46, 0.55, 0.44, 0.44, 1.3), (0.88, 0.35, 0.11, 0.3, 4.1),
                                 (0.1, 0.3, 0.08, 0.25, 2.2)):
        inside, depth = blob(u, v, cx, cy, rx, ry, seed)
        if inside:
            break
    else:
        return 0
    if depth < 0.14:
        return GLD
    for k, (a, b2) in enumerate(((0.9, 0.12), (-0.6, 0.55), (2.4, -0.8))):
        if abs(v - (a * (u - 0.5) + 0.5 + b2 * 0.3)) < 0.06 and 0.15 < u < 0.82:
            return WHT                                  # cracks
    return CHR if (u + v * 0.4) % 0.37 < 0.08 else GLL


def oil(u, v):
    """An oil slick: a ragged black splash, droplets round it, a curved grey
    sheen and a blue glint."""
    inside, depth = blob(u, v, 0.5, 0.52, 0.4, 0.42, 0.6)
    if not inside:
        for cx, cy, r in ((0.06, 0.5, 0.05), (0.93, 0.4, 0.045), (0.85, 0.8, 0.035), (0.18, 0.15, 0.04)):
            if ((u - cx) / r) ** 2 + ((v - cy) / (r * 3.5)) ** 2 < 1:
                return O
        return 0
    s = (u - 0.45) ** 2 * 3 + (v - 0.62) ** 2
    if 0.045 < s < 0.075 and v < 0.5 and 0.22 < u < 0.6:
        return GREY                                     # the sheen: an arc
    if abs(u - 0.66) < 0.035 and abs(v - 0.58) < 0.09:
        return GLD
    return O


# name, bank (the default; cars use 8-10), height / width, scale, shape.
# The demo fits a car in 0.42 r pixels and a roadside object in 0.62 r at
# depth row r (build.py's csz and ssz); `scale' is the object's share of
# that, so they keep their sizes against each other: a palm, a fir or a
# lamp 2.4 cars tall, a bush or a rock lower than a car.
OBJECTS = [
    ("car", 8, 0.62, 1.0, rival),
    ("truck", 10, 1.0, 1.0, truck),               # (racer.s: OT_CAR to OT_PCAR the vehicles)
    ("pcar", 7, 46 / 112, 1.0, player),           # the player's car, ahead: the ghost (bank 15), other players
    ("tree", 11, 1.15, 0.94, tree),
    ("palm", 11, 1.6, 1.0, palm),
    ("pine", 11, 1.8, 1.0, pine),
    ("cactus", 11, 1.4, 0.70, cactus),
    ("bush", 11, 0.62, 0.56, bush),
    ("rock", 12, 0.7, 0.60, rock),
    ("sign", 13, 0.95, 0.74, sign),
    ("lamp", 14, 2.2, 1.0, lamp),
    ("ice", 7, 0.2, 1.0, ice),                    # hazards, lying on the road: these
    ("oil", 7, 0.2, 0.9, oil),                    # two last (racer.s: OT_ICE on)
]


def object_frames(shape, aspect, scale):
    """The eight sizes: (w, h, bw, bh, pattern bytes)."""
    out = []
    for s in SIZES:
        big = s * scale
        if aspect >= 1:
            h, w = max(2, round(big)), max(2, round(big / aspect))
        else:
            w, h = max(2, round(big)), max(2, round(big * aspect))
        bw, bh = box(w), box(h)
        px = render(shape, w, h, bw, bh, s >= OUTLINE_FROM and min(w, h) >= 8, 9 if s >= OUTLINE_FROM else 5)
        out.append((w, h, bw, bh, pack4(px, 0)))
    return out


def car_halves(turn):
    """The player's car at 112x46, in two 64x64 halves (bottom rows)."""
    w, h = 112, 46
    full = render(lambda u, v: player(u, v, turn), w, h, 128, 64, True)
    left = [full[y * 128 + x] for y in range(64) for x in range(64)]
    right = [full[y * 128 + 64 + x] for y in range(64) for x in range(64)]
    return left, right


def panel():
    """The menu's panel, 192 x 128, rounded corners: an outline, a teal
    frame with a light line along it, a dark line inside, a dark teal
    ground.  Symmetric, so its corner and its top edge, mirrored, make it."""
    w, h, rad = 192, 128, 9
    img = [[0] * w for _ in range(h)]
    for y in range(h):
        for x in range(w):
            cx = min(x, w - 1 - x) + 0.5
            cy = min(y, h - 1 - y) + 0.5
            if cx < rad and cy < rad:
                d = rad - math.hypot(rad - cx, rad - cy)     # depth in from the edge
            else:
                d = min(cx, cy)
            if d < 0:
                continue
            if d < 1:
                img[y][x] = O
            elif d < 3:
                img[y][x] = B3
            elif d < 4:
                img[y][x] = B4
            elif d < 6:
                img[y][x] = B2
            elif d < 7:
                img[y][x] = O
            else:
                img[y][x] = B0
    corner = [v for row in img[:64] for v in row[:64]]
    edge = [v for row in img[:64] for v in row[64:128]]
    return img, corner, edge


LOGO_FONT = {
    "R": ["11110", "11011", "11011", "11110", "11011", "11011", "11011"],
    "A": ["01110", "11011", "11011", "11111", "11011", "11011", "11011"],
    "C": ["01111", "11000", "11000", "11000", "11000", "11000", "01111"],
    "E": ["11111", "11000", "11000", "11110", "11000", "11000", "11111"],
    "X": ["11011", "11011", "01110", "01110", "01110", "11011", "11011"],
    "-": ["00000", "00000", "00000", "01110", "00000", "00000", "00000"],
}


def logo(text="X-RACER"):
    """The menu's title, 176 x 32: bold letters of 4 x 4 cells, slanted,
    chrome above a red stripe and teal below, outlined, with a shadow."""
    w, h, cell, gap = 176, 32, 4, 3
    lw = 5 * cell
    th = 7 * cell                                   # 28 rows
    total = len(text) * lw + (len(text) - 1) * gap + th // 4
    x0, y0 = (w - total) // 2, 1
    shade = [WHT] * 4 + [CHR] * 5 + [GREY] * 3 + [REDL] * 2 + [RED] * 2 + [B4] * 3 + [B3] * 4 + [B2] * 5
    img = [[0] * w for _ in range(h)]
    for y in range(th):
        slant = (th - 1 - y) // 4
        for x in range(w):
            lx = x - x0 - slant
            if lx < 0:
                continue
            k, r = divmod(lx, lw + gap)
            if k >= len(text) or r >= lw:
                continue
            if LOGO_FONT[text[k]][y // cell][r // cell] == "1":
                img[y0 + y][x] = shade[y]
    out = [row[:] for row in img]
    for y in range(h):                              # shadow, then the outline
        for x in range(w):
            if not img[y][x] and x > 0 and y > 0 and img[y - 1][x - 1]:
                out[y][x] = O
    for y in range(h):
        for x in range(w):
            if out[y][x]:
                continue
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                xx, yy = x + dx, y + dy
                if 0 <= xx < w and 0 <= yy < h and img[yy][xx]:
                    out[y][x] = O
                    break
    return out


def shadow():
    """The car's shadow on the road while it jumps: 64x8 8-bit (shown at
    double width), a solid ellipse in the car bank's outline colour (entry
    113); no stippled rim (sprites are not see-through: over a light road
    the stipple read as black and white)."""
    out = bytearray(64 * 8)
    for y in range(8):
        for x in range(64):
            d = ((x + 0.5 - 32) / 29) ** 2 + ((y + 0.5 - 4) / 3.6) ** 2
            if d < 0.85:
                out[y * 64 + x] = 7 * 16 + O
    return bytes(out)


def flags():
    """The winner's checkered flag, two frames of its wave, 32x32 4-bit
    in the car's bank: a pole on the left (a gold knob), the cloth pinned
    to it, waving more toward its free end, black and white squares (the
    white shaded grey where the cloth turns away), outlined."""
    out = []
    for k in range(2):
        img = [[0] * 32 for _ in range(32)]
        ph = k * math.pi
        for x in range(4, 31):                      # the cloth, column by column
            u = (x - 4) / 26
            dy = 2.6 * u * math.sin(2 * math.pi * 1.1 * u - ph)
            slope = math.cos(2 * math.pi * 1.1 * u - ph)
            top = 5 + dy
            for y in range(32):
                v = (y + 0.5 - top) / 17
                if not 0 <= v < 1:
                    continue
                sq = (int(u * 6.5) + int(v * 4)) & 1
                if sq:
                    img[y][x] = O
                else:
                    img[y][x] = GREY if slope * u > 0.35 else (CHR if slope * u > 0.1 else WHT)
        for y in range(3, 31):                      # the pole
            img[y][2] = CHR
            img[y][3] = GREY
        img[2][2] = img[2][3] = GLD
        img[1][2] = GLL
        src = [row[:] for row in img]               # the outline
        for y in range(32):
            for x in range(32):
                if src[y][x]:
                    continue
                if any(0 <= x + dx < 32 and 0 <= y + dy < 32 and src[y + dy][x + dx]
                       for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1))):
                    img[y][x] = O
        out.append(img)
    return out


def bolt():
    """A lightning bolt, 16x64 in the car's bank (shown at double width):
    a jagged white core in zigzag strokes with a pale glow, from the
    clouds down, and a thinner branch off to one side.  Fixed seed."""
    rnd = random.Random(1888)
    img = [[0] * 16 for _ in range(64)]

    def put(x, y, glow):
        img[y][x] = WHT
        for gx in ((x - 1, x + 1) if glow else (x + 1,)):
            if 0 <= gx < 16 and img[y][gx] == 0:
                img[y][gx] = GLL

    def path(x, y, y1, d, lo, hi, glow):
        while y < y1:
            n = rnd.randrange(4, 11)                # a stroke: n rows one way
            for _ in range(n):
                if y >= y1:
                    break
                nx = max(lo, min(hi, x + d)) if rnd.random() < 0.45 else x
                put(x, y, glow)
                if nx != x:
                    put(nx, y, glow)                # (joined, no gaps)
                x, y = nx, y + 1
            d = -d if rnd.random() < 0.8 else d
            if x <= lo:
                d = 1
            if x >= hi:
                d = -1
        return x
    x = path(6, 0, 26, 1, 2, 13, True)
    path(x, 26, 64, -1, 2, 13, True)
    path(x, 26, 46, -1 if x > 7 else 1, 1, 14, False)     # the branch
    return img


def weather():
    """The falling weather's drops, each its own small sprite: four rain
    patterns, 16x32 (three thin streaks each, slanted a pixel across every
    4 down as the drops move, pale blue with a white head), then four snow,
    16x16 at double width (two or three flakes: a dot, a cross, a small
    block).  The car's
    bank.  Fixed seed."""
    rnd = random.Random(2024)
    out = []
    for i in range(4):
        img = [[0] * 16 for _ in range(32)]
        for k, (x0, y0) in enumerate(((rnd.randrange(3), rnd.randrange(8)),
                                      (4 + rnd.randrange(3), 10 + rnd.randrange(8)),
                                      (9 + rnd.randrange(3), 20 + rnd.randrange(6)))):
            n = rnd.randrange(8, 13)
            for j in range(n):
                y = y0 + j
                if y < 32:
                    img[y][min(15, x0 + j // 4)] = WHT if j >= n - 2 else GLL
        out.append(img)
    shapes = [[(0, 0), (0, 1)], [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)],
              [(0, 0), (1, 0), (0, 1), (1, 1)], [(0, 0), (1, 1)]]
    for i in range(4):
        img = [[0] * 16 for _ in range(16)]
        for k in range(2 + (i & 1)):                 # (shown at double width)
            x, y = 2 + 4 * k + rnd.randrange(3), 2 + rnd.randrange(12)
            for dx, dy in shapes[(i + k) % 4]:
                img[y + dy][x + dx] = WHT if (dx, dy) == (0, 0) else CHR
        out.append(img)
    return out


def spin_frames(out):
    """Write racer_spin.bin from the spin's pictures (src/art/racer_spin,
    racer_spin.py) and return each frame's double-width flag."""
    import racer_spin
    art = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "art", "racer_spin")
    frames = racer_spin.frames_from_pictures(art)
    data = bytearray()
    for _, left, right in frames:
        data += pack4(left, 7) + pack4(right, 7)
    open(os.path.join(out, "racer_spin.bin"), "wb").write(data)
    print(f"spin: {len(frames)} frames ({len(data)} bytes)")
    return [int(d) for d, _, _ in frames]


def pspin_frames():
    """The player's car turned (the spin's views 1-8, from its pictures) at
    each of the eight sizes, for the other cars in a race: (w, h, bw, bh,
    pattern bytes, double) each, views in order.  A view is as wide as the
    spin's frame at that size (the car 112 wide straight on at size 64...
    its box at size s: s / 112 of the 112-wide pictures); wider than a box
    (64): drawn at half width, shown at double."""
    import racer_spin
    art = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "art", "racer_spin")
    out = []
    for u in range(1, racer_spin.STEPS // 2 + 1):
        path = os.path.join(art, f"view_{u}.png")
        for sz in SIZES:
            f = sz / 112
            width = max(2, round(racer_spin.WIDTHS[u] * f))
            ol = sz >= OUTLINE_FROM
            half = width + (2 if ol else 0) > 64
            img = racer_spin.from_picture(path, width, half, max(1, round(racer_spin.MAXH * f)))
            h, w = img.shape
            bw, bh = box(min(64, w + (2 if ol else 0))), box(min(64, h + (1 if ol else 0)))
            px = [0] * (bw * bh)
            x0, y0 = max(0, (bw - w) // 2), bh - h
            for y in range(h):
                for x in range(min(w, bw)):
                    px[(y0 + y) * bw + x0 + x] = int(img[y, x])
            if ol:
                src = list(px)
                for y in range(bh):
                    for x in range(bw):
                        if src[y * bw + x]:
                            continue
                        for (dx, dy) in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                            xx, yy = x + dx, y + dy
                            if 0 <= xx < bw and 0 <= yy < bh and src[yy * bw + xx]:
                                px[y * bw + x] = 1
                                break
            out.append((w, h, bw, bh, pack4(px, 0), half))
    return out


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
    # lightning in the night stage: its road and sky colours (16-111) lit up
    flash = [lerp(c, (215, 220, 255), 0.62) for c in pals[3][:96]]
    open(os.path.join(out, "racer_flash.bin"), "wb").write(pal_bytes(flash))
    # the road's colours (16-47) in the weather, by stage: wet (darker,
    # a blue sheen), then snowy (toward a grey-white slush)
    wet = []
    for st in range(4):
        cols = pals[st][:32]
        wet += [lerp(c, (20, 28, 48), 0.30) for c in cols]
        wet += [lerp(c, (214, 220, 232), 0.28) for c in cols]
    open(os.path.join(out, "racer_wet.bin"), "wb").write(pal_bytes(wet))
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
    for name, bank, aspect, scale, shape in OBJECTS:
        inc.append(f"OT_{name.upper():<7}= {len(offs) // len(SIZES)}")
        frames = object_frames(shape, aspect, scale)
        for (w, h, bw, bh, data) in frames:
            offs.append(len(obj))
            codes.append({8: 0, 16: 1, 32: 2, 64: 3}[bw] << 2 | {8: 0, 16: 1, 32: 2, 64: 3}[bh] << 4)
            ws.append(bw)
            hs.append(bh)
            obj += data
        for (w, h, bw, bh, data) in frames:
            sheet.append((bank, bw, bh, [c for v in data for c in (v >> 4, v & 15)]))
    # the player's car turned, for the other cars' spins: its own tables
    # (build.py puts them under the KERNAL: sp_xl ... sp_dbl), kind OT_PSPIN
    # + view - 1, entry (view - 1) * 8 + size
    inc.append(f"OT_PSPIN = {len(OBJECTS)}             ; (the views of a spin, 1-8: OT_PSPIN to + 7)")
    sp = [[] for _ in range(9)]
    for (w, h, bw, bh, data, half) in pspin_frames():
        o = len(obj)
        for i, v in enumerate((o & 255, (o >> 8) & 255, o >> 16,
                               {8: 0, 16: 1, 32: 2, 64: 3}[bw] << 2 | {8: 0, 16: 1, 32: 2, 64: 3}[bh] << 4,
                               bw, bh, (bw * bh // 2) & 255, (bw * bh // 2) >> 8, 1 if half else 0)):
            sp[i].append(v)
        obj += data
        sheet.append((7, bw, bh, [c for v in data for c in (v >> 4, v & 15)]))
    open(os.path.join(out, "racer_ospin.bin"), "wb").write(bytes(v for t in sp for v in t))
    open(os.path.join(out, "racer_obj.bin"), "wb").write(obj)
    inc.append("ot_bank: .byte " + ", ".join(str(o[1]) for o in OBJECTS) + ", 7" * 8)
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
    dbl = spin_frames(out)
    inc.append("; the spin's frames 1-8: shown at double width")
    inc.append("spin_dbl: .byte 0, " + ", ".join(str(d) for d in dbl))
    open(os.path.join(out, "racer_gen.inc"), "w", newline="\n").write("\n".join(inc) + "\n")
    print(f"objects: {len(OBJECTS)} kinds, {len(obj)} bytes")

    # a sheet of every size, a row an object, to look at
    n = len(SIZES)
    sw = max(sum(b[1] + 4 for b in sheet[i:i + n]) for i in range(0, len(sheet), n))
    img = [[0] * sw for _ in range(68 * ((len(sheet) + n - 1) // n))]
    for i, (bank, bw, bh, px) in enumerate(sheet):
        if i % n == 0:
            x = 0
        y0 = 68 * (i // n) + 64 - bh
        for y in range(bh):
            for xx in range(bw):
                v = px[y * bw + xx]
                img[y0 + y][x + xx] = bank * 16 + v if v else 0
        x += bw + 4
    save_png(os.path.join(out, "racer_obj.png"), img, rgb)

    car = bytearray()
    l0, _ = car_halves(0.0)
    l1, r1 = car_halves(1.0)
    for half in (l0, l1, r1):
        car += pack4(half, 7)
    open(os.path.join(out, "racer_car.bin"), "wb").write(car)
    open(os.path.join(out, "racer_bolt.bin"), "wb").write(
        pack4([v for row in bolt() for v in row], 7))
    open(os.path.join(out, "racer_shadow.bin"), "wb").write(shadow())
    open(os.path.join(out, "racer_flags.bin"), "wb").write(
        b"".join(pack4([v for row in img for v in row], 7) for img in flags()))
    open(os.path.join(out, "racer_wx.bin"), "wb").write(
        b"".join(pack4([v for row in img for v in row], 7) for img in weather()))
    pimg, corner, edge = panel()
    pdata = bytearray()                             # without the title (the
    for py in (0, 64):                              # INFORMATION pages)
        for px in (0, 64, 128):
            pdata += pack4([v for row in pimg[py:py + 64] for v in row[px:px + 64]], 7)
    open(os.path.join(out, "racer_panel2.bin"), "wb").write(pdata)
    limg = logo()
    for y, row in enumerate(limg):                  # the title on the panel's top
        for x, v in enumerate(row):
            if v:
                pimg[6 + y][8 + x] = v
    pdata = bytearray()
    for py in (0, 64):
        for px in (0, 64, 128):
            pdata += pack4([v for row in pimg[py:py + 64] for v in row[px:px + 64]], 7)
    open(os.path.join(out, "racer_panel.bin"), "wb").write(pdata)
    save_png(os.path.join(out, "racer_panel.png"), [[(112 + v if v else 0) for v in row] for row in pimg], rgb)
    cimg = [[(112 + v if v else 0) for v in (l1[y * 64:(y + 1) * 64] + r1[y * 64:(y + 1) * 64])] +
            [0] * 8 + [(112 + v if v else 0) for v in (l0[y * 64:(y + 1) * 64] + l0[y * 64:(y + 1) * 64][::-1])]
            for y in range(64)]
    save_png(os.path.join(out, "racer_car.png"), cimg, rgb)


if __name__ == "__main__":
    main()
