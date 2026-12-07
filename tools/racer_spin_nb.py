# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""racer_spin_nb - the racer car's spin views, drawn by an image model
(Gemini's gemini-2.5-flash-image, "nano-banana") from the hand-drawn car.

  racer_spin_nb.py refs DIR       write DIR/ref_rear.png (the hand-drawn car)
                                  and DIR/pose_1-8.png (racer_spin.py's solid,
                                  turned: only a pose guide)
  racer_spin_nb.py DIR [u ...]    ask for views u (1-8): DIR/gen_u.png

Needs GEMINI_API_KEY.  The views picked (some take a second try) go to
demos/art/racer_spin/view_u.png, made 768 pixels wide, 64 colours; gen_racer
turns them into the sprite frames.
"""

import base64, json, os, sys, urllib.request

MODEL = os.environ.get("NB_MODEL", "gemini-2.5-flash-image")
URL = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent"
KEY = os.environ["GEMINI_API_KEY"]

VIEWS = {
    1: "turned only slightly, 22.5 degrees: almost straight from behind like Image 1, the whole back with both tail lights fully visible and wide, and only a thin sliver of the right flank showing on the right; the car is still much wider than it is long on screen",
    2: "turned 45 degrees: a rear three-quarter view, the back and the right flank equally, the nose pointing away to the right",
    3: "turned 67.5 degrees: mostly the right flank, a little of the back, the nose pointing right and a little away",
    4: "turned 90 degrees: the right side in full profile, the nose pointing right, the tail and spoiler on the left",
    5: "turned 112.5 degrees: mostly the right flank, a little of the front, the nose pointing right and a little towards the viewer",
    6: "turned 135 degrees: a front three-quarter view, the front and the right flank equally, the nose towards the viewer on the right",
    7: "turned 157.5 degrees: almost straight from the front, both headlights and the grille facing the viewer, and only a thin sliver of the right flank showing on the LEFT side of the image (the car's nose is slightly towards the left)",
    8: "turned 180 degrees: seen straight from the front, headlights and grille towards the viewer",
}


def part_img(path):
    return {"inline_data": {"mime_type": "image/png", "data": base64.b64encode(open(path, "rb").read()).decode()}}


def ask(d, u):
    prompt = (
        "Image 1 is a pixel-art game sprite of a teal sports coupe seen from directly behind. "
        "Image 2 is only a rough pose guide: a simple 3D model of the same kind of car, " + VIEWS[u] + ". "
        "Redraw the car of Image 1 in exactly the orientation of Image 2, as a matching pixel-art sprite "
        "for the same game: the same car (low wide coupe, teal paint with the same dark-to-light shading, "
        "dark tinted glass with light streaks, the red and amber tail lights, the rear deck spoiler, black tyres, "
        "a one-pixel black outline), the same chunky pixel-art style and limited colour palette, "
        "seen from the same camera just slightly above the car. Keep its proportions believable for a sports coupe "
        "about twice as long as it is wide. Plain flat magenta (#FF00FF) background, no shadow, no ground, no text, "
        "one car only, centred, filling most of the width.")
    body = {"contents": [{"parts": [{"text": prompt}, part_img(f"{d}/ref_rear.png"), part_img(f"{d}/pose_{u}.png")]}],
            "generationConfig": {"responseModalities": ["IMAGE", "TEXT"]}}
    req = urllib.request.Request(URL, data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", "x-goog-api-key": KEY})
    with urllib.request.urlopen(req, timeout=180) as r:
        res = json.loads(r.read())
    for c in res.get("candidates", []):
        for p in c.get("content", {}).get("parts", []):
            blob = p.get("inline_data") or p.get("inlineData")
            if blob:
                open(f"{d}/gen_{u}.png", "wb").write(base64.b64decode(blob["data"]))
                return "ok"
            if "text" in p:
                print(u, "text:", p["text"][:200])
    return "no image: " + json.dumps(res)[:300]


def refs(d):
    import math
    import numpy as np
    from PIL import Image
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import gen_racer as g
    import racer_spin as rs
    pal = np.array([(255, 0, 255)] + g.car_bank(g.CAR_BODY[7]), np.uint8)
    l0, _ = g.car_halves(0.0)
    L = np.array(l0).reshape(64, 64)
    Image.fromarray(pal[np.hstack([L, L[:, ::-1]])]).resize((1024, 512), Image.NEAREST).save(f"{d}/ref_rear.png")
    for u in range(1, 9):
        im, dep = rs.render(u * 2 * math.pi / 16, 320, 64, rs.SPIN_SX, rs.SPIN_SY, 160, 40)
        im = rs.outline(im, dep)
        x0, x1, y0, y1 = rs.bbox(im)
        im = im[max(0, y0 - 2):y1 + 3, max(0, x0 - 2):x1 + 3]
        Image.fromarray(pal[im]).resize((im.shape[1] * 4, im.shape[0] * 4), Image.NEAREST).save(f"{d}/pose_{u}.png")


if __name__ == "__main__":
    if sys.argv[1] == "refs":
        os.makedirs(sys.argv[2], exist_ok=True)
        refs(sys.argv[2])
        sys.exit()
    d = sys.argv[1]
    for u in [int(a) for a in sys.argv[2:]] or range(1, 9):
        try:
            print(u, ask(d, u), flush=True)
        except Exception as e:
            print(u, "error", e, flush=True)
