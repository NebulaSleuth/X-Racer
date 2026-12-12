# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""racer_spin - the racer's player car as a solid, drawn turned, for its
spin after a crash (gen_racer.py writes the frames).

The car is rounded boxes and cylinders (signed distances, marched with
numpy), in metres: x to its right, y up, z forward.  It is seen from
behind and a little above with an orthographic camera, flattened the way
the hand-drawn car is (SPIN_SY < SPIN_SX), and coloured with the car
bank's indices (gen_racer: O, B0-B4, TYRE, GREY, GLD, GLL, RED, REDL,
AMB, CHR, WHT), lit from above, with an outline round it and along its
edges.  Frame u (1-8) is the car turned u * 22.5 degrees, its nose to the
right; frames 9-15 are frames 7-1 mirrored, and 0 is the hand-drawn car.
"""

import math

import numpy as np

O, B0, B1, B2, B3, B4, TYRE, GREY, GLD, GLL, RED, REDL, AMB, CHR, WHT = range(1, 16)

SPIN_SX = 56.0                  # pixels a metre across (the car 112 wide from behind)
SPIN_SY = 38.0                  # pixels a metre up (as flat as the hand-drawn car)
PITCH = math.radians(10)         # the camera looks down this much
STEPS = 16                      # turns in a spin
SS = 4                          # samples a pixel, each way
NEED = 9                        # of SS * SS, for a pixel to be drawn

BODY, CABIN, SPOILER, WHEEL = range(4)
WHEELS = [(sx * 0.84, 0.34, sz * 1.20) for sx in (-1, 1) for sz in (-1, 1)]


def _rbox(p, c, b, r):
    q = np.abs(p - np.asarray(c)) - (np.asarray(b) - r)
    return np.linalg.norm(np.maximum(q, 0), axis=-1) + np.minimum(q.max(axis=-1), 0) - r


def _cyl_x(p, c, rad, hw):
    d = p - np.asarray(c)
    a = np.sqrt(d[..., 1] ** 2 + d[..., 2] ** 2) - rad
    b = np.abs(d[..., 0]) - hw
    q = np.stack([a, b], -1)
    return np.linalg.norm(np.maximum(q, 0), axis=-1) + np.minimum(q.max(axis=-1), 0)


def parts(p):
    """The distance to each part, (N, 4)."""
    x, y, z = p[..., 0], p[..., 1], p[..., 2]
    # the body: a long rounded slab, the bonnet sloping down to the nose
    pb = p.copy()
    pb[..., 1] = y + np.clip(z - 0.4, 0, None) * 0.12
    body = _rbox(pb, (0, 0.53, 0), (0.95, 0.25, 1.95), 0.18)
    # the cabin: narrower and shorter at the top (raked glass all round)
    t = np.clip(y - 0.76, 0, 0.40) / 0.40
    pc = np.stack([x / (1 - 0.22 * t), y, (z + 0.30) / (1 - 0.42 * t)], -1)
    cabin = _rbox(pc, (0, 0.95, 0), (0.76, 0.20, 0.95), 0.16) * 0.75
    # the spoiler on two stalks
    sp = np.minimum(_rbox(p, (0, 0.90, -1.80), (0.93, 0.025, 0.13), 0.02),
                    np.minimum(_rbox(p, (0.56, 0.82, -1.80), (0.035, 0.08, 0.05), 0.01),
                               _rbox(p, (-0.56, 0.82, -1.80), (0.035, 0.08, 0.05), 0.01)))
    wheel = np.min(np.stack([_cyl_x(p, c, 0.34, 0.15) for c in WHEELS], -1), axis=-1)
    return np.stack([body, cabin, sp, wheel], -1)


def scene(p):
    return parts(p).min(axis=-1)


def normals(p):
    e = 0.004
    n = np.stack([scene(p + np.array(d)) - scene(p - np.array(d))
                  for d in ((e, 0, 0), (0, e, 0), (0, 0, e))], -1)
    return n / np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-9)


def rot_y(a):
    c, s = math.cos(a), math.sin(a)
    return np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]])


def colour(mat, p, n, nw, light, half):
    """Bank indices for hits: material, car-frame point and normal, the
    normal turned to the camera's frame."""
    x, y, z = p[:, 0], p[:, 1], p[:, 2]
    ax = np.abs(x)
    lam = np.clip(nw @ light, 0, 1)
    spec = nw @ half
    v = 0.22 + 0.78 * lam
    paint = np.where(v < 0.42, B0, np.where(v < 0.60, B1, np.where(v < 0.80, B2, B3)))
    paint = np.where(spec > 0.975, B4, paint)
    out = paint.copy()
    # the cabin's glass: all but its roof and the strip below the glass
    glass = (mat == CABIN) & (n[:, 1] < 0.6) & (y > 0.80)
    out = np.where(glass, np.where(nw[:, 1] > 0.25, GLL, GLD), out)
    out = np.where((mat == CABIN) & (n[:, 1] < 0.6) & (y <= 0.80) & (y > 0.77), O, out)
    # the tail: lights either side, the plate between
    rear = (mat == BODY) & (n[:, 2] < -0.55)
    tl = rear & (y > 0.47) & (y < 0.63) & (ax > 0.30) & (ax < 0.90)
    out = np.where(tl, np.where(ax > 0.80, AMB, np.where(y > 0.565, REDL, RED)), out)
    out = np.where(rear & (ax < 0.19) & (y > 0.39) & (y < 0.50), WHT, out)
    # the nose: headlights and a dark grille
    front = (mat == BODY) & (n[:, 2] > 0.55)
    out = np.where(front & (y > 0.47) & (y < 0.60) & (ax > 0.40) & (ax < 0.88), WHT, out)
    out = np.where(front & (ax < 0.34) & (y > 0.33) & (y < 0.45), O, out)
    # the sill: a dark line low on the sides
    out = np.where((mat == BODY) & (np.abs(n[:, 0]) > 0.6) & (y < 0.36), B0, out)
    # wheels: tyres, a grey rim with a bright top on the outer face
    if (mat == WHEEL).any():
        wz = np.where(z > 0, 1.20, -1.20)
        rad = np.hypot(y - 0.34, z - wz)
        face = np.abs(n[:, 0]) > 0.6
        rim = np.where(rad < 0.07, O, np.where((y > 0.34) & (rad > 0.13), CHR, GREY))
        out = np.where(mat == WHEEL, np.where(face & (rad < 0.21), rim, TYRE), out)
    # underneath: the outline colour
    out = np.where(n[:, 1] < -0.45, O, out)
    return out


def render(angle, w, h, sx, sy, cx, cy):
    """The car turned `angle' (radians, nose to the right), in a w x h image
    of bank indices (0 clear); the car's middle, on the ground, at pixel
    (cx, cy).  Also returns each pixel's depth (inf where clear)."""
    W, H = w * SS, h * SS
    px = (np.arange(W) + 0.5) / SS - cx
    py = (np.arange(H) + 0.5) / SS - cy
    X, Y = np.meshgrid(px / sx, -py / sy)
    cp, sp = math.cos(PITCH), math.sin(PITCH)
    fwd = np.array([0, -sp, cp])
    up = np.array([0, cp, sp])
    o = (X[..., None] * np.array([1.0, 0, 0]) + Y[..., None] * up - 8 * fwd).reshape(-1, 3)
    R = rot_y(-angle)                          # the world into the car's frame
    oc = o @ R.T
    dc = R @ fwd
    t = np.zeros(len(oc))
    hit = np.zeros(len(oc), bool)
    live = np.ones(len(oc), bool)
    for _ in range(90):
        idx = np.nonzero(live)[0]
        if not len(idx):
            break
        d = scene(oc[idx] + t[idx, None] * dc)
        t[idx] += np.maximum(d, 0.002)
        done = d < 0.003
        hit[idx[done]] = True
        live[idx[done | (t[idx] > 16)]] = False
    img = np.zeros(len(oc), int)
    depth = np.full(len(oc), np.inf)
    hi = np.nonzero(hit)[0]
    if len(hi):
        p = oc[hi] + t[hi, None] * dc
        mat = parts(p).argmin(axis=-1)
        n = normals(p)
        nw = n @ R                             # back to the camera's frame
        light = np.array([-0.45, 0.80, -0.40])
        light /= np.linalg.norm(light)
        view = -fwd
        half = (light + view) / np.linalg.norm(light + view)
        img[hi] = colour(mat, p, n, nw, light, half)
        depth[hi] = t[hi]
    img = img.reshape(H, W)
    depth = depth.reshape(H, W)
    # a pixel: the most common index of its samples, where enough of them hit
    out = np.zeros((h, w), int)
    dep = np.full((h, w), np.inf)
    blk = img.reshape(h, SS, w, SS).transpose(0, 2, 1, 3).reshape(h, w, SS * SS)
    dblk = depth.reshape(h, SS, w, SS).transpose(0, 2, 1, 3).reshape(h, w, SS * SS)
    for yy in range(h):
        for xx in range(w):
            s = blk[yy, xx]
            s = s[s > 0]
            if len(s) < NEED:
                continue
            c = np.bincount(s, minlength=16)
            out[yy, xx] = max(range(16), key=lambda k: (c[k], k))
            dep[yy, xx] = np.median(dblk[yy, xx][np.isfinite(dblk[yy, xx])])
    return out, dep


def outline(img, dep):
    """Index 1 next to the car's silhouette, and on the far side of a jump
    in depth (a wheel behind the body, the body behind the cabin)."""
    h, w = img.shape
    out = img.copy()
    for yy in range(h):
        for xx in range(w):
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                x2, y2 = xx + dx, yy + dy
                if not (0 <= x2 < w and 0 <= y2 < h) or not img[y2, x2]:
                    continue
                if not img[yy, xx] or dep[yy, xx] - dep[y2, x2] > 0.45:
                    out[yy, xx] = O
                    break
    return out


def bbox(img):
    ys, xs = np.nonzero(img)
    return xs.min(), xs.max(), ys.min(), ys.max()


def frames():
    """Frames 1-8: (double, left 64x64, right 64x64) each, as lists of
    indices; double: shown at double width (128 x 64 pixels across 256)."""
    # where the ground point goes: the lowest the car reaches at any turn,
    # on the bottom row
    lows = []
    for u in range(STEPS // 2 + 1):
        img, _ = render(u * 2 * math.pi / STEPS, 320, 64, SPIN_SX, SPIN_SY, 160, 40)
        lows.append(bbox(img)[3])
    cy = 40 + 62 - max(lows)
    out = []
    for u in range(1, STEPS // 2 + 1):
        a = u * 2 * math.pi / STEPS
        img, dep = render(a, 320, 64, SPIN_SX, SPIN_SY, 160, cy)
        x0, x1, y0, _ = bbox(img)
        assert y0 >= 1, (u, y0)
        double = max(160 - x0, x1 - 160) + 1 > 63
        if double:
            sx = SPIN_SX / 2
            img, dep = render(a, 128, 64, sx, SPIN_SY, 64, cy)
            x0, x1, _, _ = bbox(img)
            k = 1.0
            while x0 < 1 or x1 > 126:          # the longest turns: a little smaller
                k *= 0.98
                img, dep = render(a, 128, 64, sx * k, SPIN_SY * k, 64, cy)
                x0, x1, _, _ = bbox(img)
        else:
            img, dep = render(a, 128, 64, SPIN_SX, SPIN_SY, 64, cy)
        img = outline(img, dep)
        left = [int(v) for v in img[:, :64].reshape(-1)]
        right = [int(v) for v in img[:, 64:].reshape(-1)]
        out.append((double, left, right))
    return out


# ---------------------------------------------------------------- the frames

# The spin's frames are drawn from pictures (demos/art/racer_spin/view_u.png,
# made from the hand-drawn car by an image model, tools/racer_spin_nb.py,
# with the solid above as the pose guide): on a magenta ground, at any
# size.  Each is cut out, scaled to its width on screen (pixels), snapped
# to the car bank's colours and outlined.
# each view's width on screen: the solid's at 77% (one scale, so the car
# keeps its size and shape as it turns; the long views at double width)
WIDTHS = {1: 141, 2: 177, 3: 187, 4: 172, 5: 187, 6: 177, 7: 140, 8: 92}
MAXH = 56                       # rows at most, above the bottom one
# when a cell's colour is picked, these count extra, so small lights and
# the outline are not lost among the paint
BOOST = {O: 1.6, RED: 4.0, REDL: 4.0, AMB: 3.0, WHT: 2.5, GLL: 1.5, CHR: 2.0}


def bank_rgb():
    import gen_racer
    return gen_racer.car_bank(gen_racer.CAR_BODY[7])      # indices 1-15


_LOADED = {}


def _load(path):
    """A picture cut out and snapped to the bank's colours: (car mask, the
    bank index of each pixel), once a picture."""
    if path not in _LOADED:
        from PIL import Image
        im = np.asarray(Image.open(path).convert("RGB")).astype(float)
        r, g, b = im[..., 0], im[..., 1], im[..., 2]
        car = ~((r > 140) & (b > 140) & (g < 120) & (r - g > 70) & (b - g > 70))
        ys, xs = np.nonzero(car)
        y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
        im, car = im[y0:y1, x0:x1], car[y0:y1, x0:x1]
        H, W = car.shape
        pal = np.array(bank_rgb(), float)
        wgt = np.array([2.0, 4.0, 3.0])
        idx = np.empty((H, W), int)
        for y in range(H):                      # (row by row: memory)
            d = (((im[y, :, None, :] - pal[None, :, :]) ** 2) * wgt).sum(-1)
            idx[y] = d.argmin(-1) + 1
        _LOADED[path] = (car, idx)
    return _LOADED[path]


def from_picture(path, width, half, maxh=MAXH):
    """Bank indices, (h, w) with w = width (or width / 2 with `half'), at
    most `maxh' rows: each of the picture's pixels snapped to the bank's
    colours first, then each cell takes its most common colour (BOOST
    weighting), with no blending, where most of the cell is car."""
    car, idx = _load(path)
    H, W = car.shape
    h = max(1, round(width * H / W))
    if h > maxh:
        width, h = max(1, round(width * maxh / h)), maxh
    w = max(1, (width + 1) // 2 if half else width)
    boost = np.ones(16)
    for k, v in BOOST.items():
        boost[k] = v
    ye = np.linspace(0, H, h + 1).round().astype(int)
    xe = np.linspace(0, W, w + 1).round().astype(int)
    out = np.zeros((h, w), int)
    for cy in range(h):
        for cx in range(w):
            cm = car[ye[cy]:ye[cy + 1], xe[cx]:xe[cx + 1]]
            if cm.mean() < 0.5:
                continue
            cnt = np.bincount(idx[ye[cy]:ye[cy + 1], xe[cx]:xe[cx + 1]][cm], minlength=16) * boost
            out[cy, cx] = int(cnt.argmax())
    return out


def framed(img):
    """A car picture into a 128 x 64 frame, its middle across at 64, its
    bottom on row 62, outlined (index 1) where it meets the clear."""
    h, w = img.shape
    f = np.zeros((64, 128), int)
    x0, y0 = 64 - w // 2, 63 - h
    f[y0:y0 + h, x0:x0 + w] = img
    o = f.copy()
    for y in range(64):
        for x in range(128):
            if f[y, x]:
                continue
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                xx, yy = x + dx, y + dy
                if 0 <= xx < 128 and 0 <= yy < 64 and f[yy, xx]:
                    o[y, x] = O
                    break
    return o


def frames_from_pictures(folder):
    """Frames 1-8 from the pictures: (double, left, right), as frames()."""
    import os
    out = []
    for u in range(1, STEPS // 2 + 1):
        width = WIDTHS[u]
        half = width > 124
        f = framed(from_picture(os.path.join(folder, f"view_{u}.png"), width, half))
        out.append((half, [int(v) for v in f[:, :64].reshape(-1)], [int(v) for v in f[:, 64:].reshape(-1)]))
    return out
