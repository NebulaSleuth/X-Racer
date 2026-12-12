#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Build X-Racer.

  python build.py              art, REU image, PRG, disk image
  python build.py --check      also run it headless and save a
                               screenshot as build/racer-check.png

The game is a PRG plus an REU image that holds its tiles, sprites,
palettes, tables and music (XRAM is the REU's memory).  All of its art is
drawn by ../tools/gen_racer.py at build time (the spin views from
art/racer_spin/).  Run it in the GTK fork with:

  x64sc -vicx -reu -reusize 2048 -reuimage build/racer.reu build/racer.prg

or from its disk image (build/racer.d64), where the game loads its own
data into XRAM before it starts:

  x64sc -vicx -reu -reusize 2048 build/racer.d64
"""

import argparse
import math
import os
import subprocess
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import lzpack  # noqa: E402
import d64write  # noqa: E402
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools" / "sound"))
import sidplay  # noqa: E402

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
BUILD = HERE / "build"
ART = HERE / "art"                  # committed artwork (the spin views)
GEN = BUILD / "art"                 # procedural artwork (tools/gen_racer.py)
TOOLS = REPO / "tools"

CC65 = os.environ.get("VICX_CC65", r"D:\Repos\TimeWarrior\tools\cc65\bin")
X64SC = os.environ.get("VICX_X64SC", r"D:\Repos\vice-vicx\vice\build-headless\src\x64sc.exe")
DLLDIR = os.environ.get("VICX_DLLDIR", r"C:\msys64\ucrt64\bin")

REU_SIZE = 2 * 1024 * 1024          # -reusize 2048
SIG_XRAM = REU_SIZE - 16            # the demo's signature once its data is in XRAM
BLOCK = 8192                        # data file blocks (unpacked size, at most LD_OUT's 8 KB)
BLOCKS = {"racer": 2560}            # smaller, so the longest packed block fits under its longer program
C1541 = os.environ.get("VICX_C1541", r"D:\Repos\vice-vicx\vice\build-headless\src\c1541.exe")
D64_BYTES = 664 * 254               # free space on a 1541 disk

# demo -> assets in its REU image: (symbol, file in build/ or art/)
DEMOS = {
    "racer": [
        ("ROAD_TILES", "art/racer_road.tiles"), ("ROAD_MAP", "art/racer_road.map"),
        ("SKY_TILES", "art/racer_sky.tiles"), ("SKY_MAP", "art/racer_sky.map"),
        ("PAL", "art/racer_pal.bin"), ("FADE", "art/racer_fade.bin"),
        ("CAR", "art/racer_car.bin"), ("SPIN", "art/racer_spin.bin"), ("PANEL", "art/racer_panel.bin"), ("PANEL2", "art/racer_panel2.bin"), ("WX", "art/racer_wx.bin"), ("FLASH", "art/racer_flash.bin"), ("BOLT", "art/racer_bolt.bin"), ("SHADOW", "art/racer_shadow.bin"), ("FLAGS", "art/racer_flags.bin"), ("WET", "art/racer_wet.bin"), ("INFO", "racer_info.bin"), ("OBJ", "art/racer_obj.bin"),
        ("RAM_TABLES", "racer_ram.bin"), ("CURVES", "racer_curves.bin"),
        ("MUSIC", "racer_music.bin"),
    ],
}


RACER_SONGS = ["racer", "racer_sunset", "racer_turbo", "racer_coast", "racer_night",
               "racer_mirage", "racer_neon", "racer_storm", "racer_victory"]


def racer_files():
    """The racer's songs (music/racer*.mus, RACER_SONGS) as the SID's 25
    registers for each frame, one after another in XRAM, each song a
    register at a time (its n frames of register 0, then of 1...: slowly
    changing runs, which pack to a sixth of frame by frame and so fit the
    racer on a 1541 disk); the music fetches a frame with a 2D DMA (25 rows
    of a byte, n apart).  Where each starts and its frames / 256."""
    insts = HERE / "music" / "instruments.txt"
    data = bytearray()
    pages = []
    for name in RACER_SONGS:
        mus = HERE / "music" / f"{name}.mus"
        n, _ = sidplay.tune_frames(mus, insts)
        assert n % 256 == 0, f"{name}.mus: {n} frames, not whole pages of 256"
        pages.append((len(data), n // 256))
        frames = sidplay.render(mus, insts, n)
        for r in range(25):
            data += bytes(f[r] for f in frames)
    (BUILD / "racer_music.bin").write_bytes(bytes(data))
    racer_tables(BUILD / "racer" / "tables.inc")
    npages, nhints = racer_info()
    # the network race: the relay (RACER_RELAY host:port, the arena's
    # relay on this PC by default), the player's name, group and token
    # (RACER_NAME, RACER_GROUP, RACER_TOKEN: 16 hex digits; none: a guest)
    host, port = os.environ.get("RACER_RELAY", "192.168.1.181:6465").rsplit(":", 1)
    name = os.environ.get("RACER_NAME", "C64").upper()[:8]
    group = os.environ.get("RACER_GROUP", "").upper()[:4]
    token = bytes.fromhex(os.environ.get("RACER_TOKEN", "")) or bytes(8)
    if len(token) != 8:
        raise SystemExit("RACER_TOKEN: 16 hex digits")
    net = [f'.define RELAY_HOST "{host}"', f"RELAY_PORT = {int(port)}",
           f'.define RACER_NAME "{name}"', f'.define RACER_GROUP "{group}"',
           ".macro RACER_TOKEN", "        .byte " + ", ".join(f"${b:02X}" for b in token), ".endmacro"]
    return net + [f"NSONGS      = {len(RACER_SONGS)}", ".pushseg", ".rodata",
            "song_l:     .byte " + ", ".join(f"<(MUSIC + {p})" for p, _ in pages),
            "song_m:     .byte " + ", ".join(f">(MUSIC + {p})" for p, _ in pages),
            "song_h:     .byte " + ", ".join(f"^(MUSIC + {p})" for p, _ in pages),
            "song_n:     .byte " + ", ".join(str(n) for _, n in pages),
            ".popseg", f"NPAGES      = {npages}", f"NHINTS      = {nhints}",
            f"INFO_PAGE   = {INFO_PW * INFO_PH}", f"INFO_HINT   = {INFO_HW * INFO_HH}"]


INFO_PW, INFO_PH = 22, 14              # an INFORMATION page: characters, lines
INFO_HW, INFO_HH = 32, 4               # a hint (the bar under the menu)

def screen_codes(s):
    out = bytearray()
    for ch in s.upper():
        if "A" <= ch <= "Z":
            out.append(ord(ch) - 64)
        elif " " <= ch <= "?":
            out.append(ord(ch))
        else:
            raise SystemExit(f"racer_info.txt: no screen code for {ch!r}")
    return bytes(out)


def racer_info():
    """racer_info.txt's pages and hints, wrapped and padded, as screen codes:
    build/racer_info.bin, the pages then the hints."""
    import textwrap
    items, cur = [], None
    for line in (HERE / "racer_info.txt").read_text().split("\n"):
        if line.startswith("#"):
            continue
        if line.startswith("== "):
            cur = [line[3:].strip(), []]
            items.append(cur)
        elif cur is not None:
            cur[1].append(line)
    data = {"page": bytearray(), "hint": bytearray()}
    count = {"page": 0, "hint": 0}
    for kind, lines in items:
        w, h = (INFO_PW, INFO_PH) if kind == "page" else (INFO_HW, INFO_HH)
        paras = [p for p in "\n".join(lines).strip().split("\n\n") if p.strip()]
        out = []
        if kind == "page":                  # the title, a blank line
            first = paras[0].split("\n")
            out += [first[0], ""]
            paras = ["\n".join(first[1:])] + paras[1:]
        for i, p in enumerate(paras):
            if i and kind == "page":
                out.append("")
            out += textwrap.wrap(" ".join(p.split()), w)
        if len(out) > h:
            raise SystemExit(f"racer_info.txt: a {kind} of {len(out)} lines (at most {h}): {out[0]}")
        out += [""] * (h - len(out))
        data[kind] += b"".join(screen_codes(l.ljust(w)) for l in out)
        count[kind] += 1
    (BUILD / "racer_info.bin").write_bytes(bytes(data["page"] + data["hint"]))
    return count["page"], count["hint"]


PREPACK = {"racer": racer_files}


def run(cmd, **kw):
    subprocess.run([str(c) for c in cmd], check=True, **kw)


def make_assets():
    GEN.mkdir(parents=True, exist_ok=True)
    run([sys.executable, TOOLS / "gen_racer.py", GEN], stdout=subprocess.DEVNULL)


def pack(demo, assets):
    """Write build/<demo>.reu and build/<demo>/assets.inc."""
    image = bytearray(REU_SIZE)
    lines = [f"; assets.inc - XRAM addresses of the {demo} demo's data (generated by build.py)", ""]
    if demo in PREPACK:
        lines += PREPACK[demo]()
    pos = 0
    for item in assets:
        sym, fname = item[:2]
        if len(item) > 2:                       # an alignment of its own
            pos = (pos + item[2] - 1) & ~(item[2] - 1)
        path = BUILD / fname if (BUILD / fname).exists() else ART / fname
        data = path.read_bytes()
        if pos + len(data) > REU_SIZE:
            raise SystemExit(f"{demo}: assets do not fit in {REU_SIZE} bytes")
        image[pos:pos + len(data)] = data
        lines.append(f"{sym:<14}= ${pos:06X}")
        lines.append(f"{sym + '_LEN':<14}= {len(data)}")
        end = pos + len(data)
        pos = (pos + len(data) + 0xFF) & ~0xFF

    # the data file for loading from disk: the used part of the image, in
    # packed 8 KB blocks
    out = bytearray(b"VX")
    blocks = 0
    packmax = 0                                 # the longest packed block
    block = BLOCKS.get(demo, BLOCK)
    for a in range(0, end, block):
        raw = bytes(image[a:min(a + block, end)])
        packed = lzpack.pack(raw)
        packmax = max(packmax, len(packed))
        out += len(packed).to_bytes(2, "little") + a.to_bytes(3, "little")
        out += len(raw).to_bytes(2, "little") + packed
        blocks += 1
    out += b"\0\0"
    if blocks > 255:
        raise SystemExit(f"{demo}: {blocks} blocks; the progress bar handles up to 255")
    (BUILD / f"{demo}.dat").write_bytes(out)

    # name and checksum: a changed build loads its data again, even where
    # XRAM still holds an older build's (the MiSTer keeps the REU over resets)
    sig = f"{demo.upper()[:9]:<9} {zlib.crc32(bytes(image[:end])) & 0xFFFFFF:06X}".encode("ascii")
    image[SIG_XRAM:SIG_XRAM + 16] = sig        # a preloaded image needs no loading
    name = f"{demo.upper()}.DAT"
    lines += ["", f"SIG_XRAM      = ${SIG_XRAM:06X}", f"DATA_BLOCKS   = {blocks}",
              f"DATA_PACKMAX  = {packmax}",
              f"DATA_NAME_LEN = {len(name) + 4}",
              ".pushseg", ".rodata",
              f'data_name:    .byte "{name},S,R"',
              f'demo_sig:     .byte "{sig.decode()}"',
              f"REU_NAME_LEN  = {len(demo) + 4}",
              f'reu_name:     .byte "{demo}.reu"',      # ASCII, for the Ultimate's UCI
              f"REU_IMAGE_LEN = {REU_SIZE}",
              ".popseg"]
    (BUILD / f"{demo}.reu").write_bytes(image)
    inc = BUILD / demo
    inc.mkdir(exist_ok=True)
    (inc / "assets.inc").write_text("\n".join(lines) + "\n", newline="\n")
    if demo in EXTRAS:
        EXTRAS[demo](inc)
    return pos


# --- the racer's course ------------------------------------------------------
#
# The lap is 2^18 units (z(r) = 65536 / r: the bottom of the window, depth
# row 160, is 410 units ahead), cut into 1024-unit blocks; four stages of 64
# blocks, a checkpoint at each.  A segment: (blocks, curve, slope, kind,
# gap, sides).  Curve: the road's centre bends by this many 256ths of a
# pixel more each two-line entry (positive: to the right); slope: the grade
# the road tends to there, in units of 1/384 (16: 4%; racer_grades rounds
# the changes off); kind: the roadside object (gen_racer's OBJECTS, None for
# nothing), gap: units between them in 256s, sides: 1 left, 2 right, 3 both.

RACER_RAM = 0xC200                  # the racer's big tables in C64 RAM
RACER_CURVE_RAM = 0xE000            # and its curve tables (under the KERNAL)
RACER_Q0 = 500                      # a level-1 curve's offset at depth row 1


def racer_level(c):
    """A segment's curve as one of the levels -4 to 4."""
    a = abs(c)
    lv = 0 if a == 0 else 1 if a <= 7 else 2 if a <= 10 else 3 if a <= 13 else 4
    return lv if c >= 0 else -lv
RACER_KINDS = ["car", "truck", "pcar", "tree", "palm", "pine", "cactus", "bush", "rock", "sign", "lamp"]
RACER_STAGES = [
    # coast: palms and bushes, gentle curves, a rise
    [(4, 0, 0, "palm", 7, 3), (4, 0, 0, "bush", 7, 3), (2, 0, 0, "sign", 4, 2),
     (6, -9, 0, "palm", 7, 2), (4, 0, 12, "bush", 7, 3), (4, 0, -12, "palm", 7, 3),
     (2, 0, 0, "sign", 4, 1), (8, 10, 0, "palm", 7, 1), (4, 0, 0, "lamp", 8, 3),
     (2, 0, 0, "sign", 4, 2), (6, -14, 8, "palm", 7, 2), (4, 0, -8, "bush", 7, 3),
     (6, 6, 0, "palm", 7, 3), (8, 0, 0, "lamp", 8, 3)],
    # desert: long straights over dunes, cactus and rocks
    [(6, 0, 18, "cactus", 7, 3), (4, 0, -18, "rock", 8, 3), (2, 0, 0, "sign", 4, 1),
     (6, 12, 0, "cactus", 7, 1), (6, 0, 22, "rock", 7, 3), (6, 0, -22, "cactus", 7, 3),
     (2, 0, 0, "sign", 4, 2), (8, -10, -6, "rock", 7, 2), (6, 0, 12, "cactus", 7, 3),
     (2, 0, 0, "sign", 4, 1), (6, 15, -12, "cactus", 7, 1), (10, 0, 0, "rock", 7, 3)],
    # snow: pines, tighter bends, hills
    [(4, 0, 0, "pine", 7, 3), (2, 0, 0, "sign", 4, 2), (6, -15, 12, "pine", 7, 2),
     (4, 0, -12, "rock", 7, 3), (2, 0, 0, "sign", 4, 1), (6, 15, 0, "pine", 7, 1),
     (4, 0, 22, "pine", 7, 3), (4, 0, -22, "pine", 7, 3), (2, 0, 0, "sign", 4, 2),
     (8, -12, 0, "rock", 7, 2), (2, 0, 0, "sign", 4, 1), (6, 16, 0, "pine", 7, 1),
     (6, 0, 0, "pine", 7, 3), (8, 0, 8, "rock", 7, 3)],
    # dusk: trees and lamps, an S-bend, the run home
    [(4, 0, 0, "tree", 7, 3), (4, 0, 0, "lamp", 7, 3), (2, 0, 0, "sign", 4, 2),
     (6, -12, 0, "tree", 7, 2), (2, 0, 0, "sign", 4, 1), (6, 12, 0, "tree", 7, 1),
     (6, 0, 20, "bush", 7, 3), (6, 0, -20, "tree", 7, 3), (2, 0, 0, "sign", 4, 1),
     (8, 9, 0, "lamp", 7, 1), (6, 0, 0, "tree", 7, 3), (12, 0, 0, "lamp", 7, 3)],
]


def racer_track():
    """The segments: (start block, curve, slope, kind byte, gap, sides)."""
    segs, blk = [], 0
    for stage in RACER_STAGES:
        assert sum(s[0] for s in stage) == 64, f"a stage of {sum(s[0] for s in stage)} blocks"
        for i, (n, c, g, kind, gap, side) in enumerate(stage):
            if kind == "sign":                  # pointing into the next curve
                nxt = stage[i + 1][1] if i + 1 < len(stage) else 0
                k = RACER_KINDS.index("sign") | (0x80 if nxt > 0 else 0)
            else:
                k = 0xFF if kind is None else RACER_KINDS.index(kind)
            segs.append((blk, c, g, k, gap, side))
            blk += n
    assert blk == 256
    return segs


RACER_SBAND = 0                     # moving stripes only where a band is this many entries
                                    # (0: everywhere; the stripes fade with distance instead, gen_racer FADE)
RACER_GSCALE = 2.5                 # a segment's slope times this is its grade
RACER_GSMOOTH = 2                   # the grades are averaged over 5 blocks, twice
RACER_GSTEP = 24                    # a block's grade differs from the last by this at most


def racer_grades():
    """The grade of each of the lap's 256 blocks: the segments' slopes times
    RACER_GSCALE with the changes spread over nine blocks (a moving average,
    twice), so a hill has a round foot and a round crest.  In units of 1/384: the camera
    is 65536 / 384 units above the road, so a grade of g lifts the road's
    vanishing point g lines."""
    g = [s[2] * RACER_GSCALE for stage in RACER_STAGES for s in stage for _ in range(s[0])]
    w = RACER_GSMOOTH
    for _ in range(2):
        g = [sum(g[(i + j) % 256] for j in range(-w, w + 1)) / (2 * w + 1) for i in range(256)]
    g = [round(v) for v in g]
    assert all(abs(g[i] - g[i - 1]) <= RACER_GSTEP for i in range(256)), "a grade changes too fast"
    return g


def racer_tables(path):
    """tables.inc for the racer: the course, and tables of the depth row r
    and the distance z = 65536 / r."""
    import shutil
    path.parent.mkdir(exist_ok=True)
    shutil.copy(GEN / "racer_gen.inc", path.parent / "racer_gen.inc")
    segs = racer_track()

    def table(name, vals, fmt="{}", per=16):
        out = [f"{name}:"]
        for i in range(0, len(vals), per):
            out.append("        .byte " + ", ".join(fmt.format(v & 0xFF) for v in vals[i:i + per]))
        return out

    lines = ["; tables.inc - the racer's course and tables (generated by build.py)", "",
             f"NSEG = {len(segs)}"]
    # the big tables go to C64 RAM at RACER_RAM, copied from XRAM at the start
    ram = []
    # low byte of the distance of depth row r (for the stripes)
    ram.append(("zl", [round(65536 / r) if r else 0 for r in range(256)]))
    # the far stripes held still: one entry light (4: the dark copy), one
    # dark, by entry (page aligned, after zl)
    ram.append(("stpar", [4 * (x & 1) for x in range(256)]))
    # depth rows without the maths unit: rn[z / 16] (z < 4096; beyond, rq)
    # (8.8: rn whole rows, rnf the fraction)
    rnv = [min(255 * 256, round(256 * 65536 / max(1, 16 * i + 8))) for i in range(256)]
    ram.append(("rn", [v >> 8 for v in rnv]))
    ram.append(("rnf", [v & 255 for v in rnv]))
    # 1.5 r: half the asphalt's width at depth row r, pixels
    ram.append(("rw", [min(255, round(1.5 * r)) for r in range(256)]))
    # sizes (gen_racer's SIZES: 64 50 40 32 24 18 12 8) by depth row: a car
    # 0.42 r pixels wide, a roadside object 0.62 r tall
    sizes = [64, 50, 40, 32, 24, 18, 12, 8]

    def size_of(px):
        if px < 5:
            return 0xFF
        return min(range(8), key=lambda i: abs(math.log(sizes[i] / min(px, 64))))
    ram.append(("csz", [size_of(0.42 * r) for r in range(256)]))
    ram.append(("ssz", [size_of(0.62 * r) for r in range(256)]))
    # acceleration (256ths of a unit a frame, a frame) by speed (units a frame)
    ram.append(("acc_tab", [max(6, round(60 * max(0, 1 - v / 31) ** 1.3)) for v in range(48)]))   # (to nitro's 44)
    # curves in perspective: 500 / r (pixels) and 500 / r^2 (8.8), rows 0-160
    cu = [min(32767, round(RACER_Q0 / max(r, 1))) for r in range(161)]
    cu2 = [min(32767, round(256 * RACER_Q0 / max(r, 4) ** 2)) for r in range(161)]
    ram.append(("cu_lo", [v & 255 for v in cu]))
    ram.append(("cu_hi", [v >> 8 for v in cu]))
    ram.append(("cu2_lo", [v & 255 for v in cu2]))
    ram.append(("cu2_hi", [v >> 8 for v in cu2]))
    # the same in eighths of a row, rows 0-31 (where a curve starts)
    cuf = [min(32767, round(RACER_Q0 / max(i / 8, 1))) for i in range(256)]
    cu2f = [min(32767, round(256 * RACER_Q0 / max(i / 8, 4) ** 2)) for i in range(256)]
    ram.append(("cuf_lo", [v & 255 for v in cuf]))
    ram.append(("cuf_hi", [v >> 8 for v in cuf]))
    ram.append(("cu2f_lo", [v & 255 for v in cu2f]))
    ram.append(("cu2f_hi", [v >> 8 for v in cu2f]))
    data = bytearray()
    lines.append(f"RACER_RAM = ${RACER_RAM:04X}")
    for name, vals in ram:
        assert len(vals) <= 256
        lines.append(f"{name:<8}= ${RACER_RAM + len(data):04X}")
        data += bytes(v & 0xFF for v in vals)
    assert RACER_RAM + len(data) <= 0xD000
    (BUILD / "racer_ram.bin").write_bytes(bytes(data))
    lines.append(f"RACER_RAM_LEN = {len(data)}")
    # scroll X's part from a curve of level L at row r: -L * 500 / r, for
    # L = -4 to 4 (161 rows each), low bytes then high bytes; to CURVE_RAM
    lo, hi = bytearray(), bytearray()
    for lv in range(-4, 5):
        for r in range(161):
            v = round(-lv * min(4 * RACER_Q0, RACER_Q0 / max(r, 1)))  # (rounded last: no steps of lv)
            lo.append(v & 255)
            hi.append((v >> 8) & 255)
    # More tables behind the curves', the first seven a page each.  By
    # block: the grade, the curve's level, and how many blocks on the grade
    # or the level changes; then the grade in steps of two blocks and its
    # count, for entries of two and three lines (fewer planes to work out)
    grade = racer_grades()
    level = [0] * 256
    for i, sg in enumerate(segs):
        end = segs[i + 1][0] if i + 1 < len(segs) else 256
        for b in range(sg[0], end):
            level[b] = racer_level(sg[1])
    grade2 = [grade[b & ~1] for b in range(256)]
    grade4 = [grade[b & ~3] for b in range(256)]       # and of four, far away

    def runs(g):
        out = []
        for b in range(256):
            n = 1
            while n < 64 and (g[(b + n) % 256], level[(b + n) % 256]) == (g[b], level[b]):
                n += 1
            out.append(n)
        return out
    ram2 = [("blk_g", grade), ("blk_gq", [round(v * 2 / 3) for v in grade]),   # (jumps: grade / 384 * 256)
            ("blk_lv", level), ("blk_run", runs(grade)),
            ("blk_g2", grade2), ("blk_run2", runs(grade2)),
            ("blk_g4", grade4), ("blk_run4", runs(grade4))]
    # without the maths unit: the depth step a line, 65536 / H (8.8, 16 at
    # most), by H / 4 (H: the camera's height over the road's plane, 256 on
    # the flat); and 16 times the depth row of a distance from 4096 on, by
    # distance / 64 - 64
    kt = [min(4095, round(65536 / (4 * i + 2))) for i in range(256)]
    ram2.append(("ktab_lo", [v & 255 for v in kt]))
    ram2.append(("ktab_hi", [v >> 8 for v in kt]))
    ram2.append(("ktab3_lo", [(3 * v) & 255 for v in kt]))     # three-line entries
    ram2.append(("ktab3_hi", [(3 * v) >> 8 for v in kt]))
    ram2.append(("rq", [min(255, round(16 * 65536 / (64 * (i + 64) + 32))) for i in range(280)]))
    # near the horizon: the most an entry's centre moves from the last one,
    # by depth row (the row, at least 2), and 256 less that
    lines.append("SLIM_N = 22")
    ram2.append(("slim", [max(2, r) for r in range(22)]))
    ram2.append(("snlim", [256 - max(2, r) for r in range(22)]))
    # one-line entries above SCUT: cu(r) - cu(r + 1), the step of A / r a row
    ram2.append(("cud", [cu[r] - cu[r + 1] for r in range(23)]))
    # where the stripes stop moving: a band (64 units of z) is r^2 / 1024
    # rows, so RACER_SBAND entries of k rows (8.8, k = 8 i + 4) from depth
    # row sqrt(1024 * RACER_SBAND * k); above it they would come and go
    # (here, not below $D000: read once a region at most)
    ram2.append(("stn", [max(1, min(255, math.ceil(math.sqrt(4 * RACER_SBAND * (8 * i + 4)))))
                         for i in range(256)] if RACER_SBAND else [1] * 256))
    # the course's segments: the block each starts at, its curve, its
    # roadside objects (kind, gap, sides)
    for i, name in ((0, "seg_blk"), (1, "seg_c"), (3, "seg_kind"), (4, "seg_gap"), (5, "seg_side")):
        ram2.append((name, [sg[i] for sg in segs]))
    # where the curve tables of levels -4 to 4 are (cq_lo, cq_hi: 161 rows each)
    for name, at in (("cqt", RACER_CURVE_RAM), ("cqh", RACER_CURVE_RAM + len(lo))):
        ram2.append((name + "_lo", [(at + 161 * lv) & 255 for lv in range(9)]))
        ram2.append((name + "_hi", [(at + 161 * lv) >> 8 for lv in range(9)]))
    # the other cars' spin views: their object tables (gen_racer pspin_frames)
    sp = (GEN / "racer_ospin.bin").read_bytes()
    n = len(sp) // 9
    for i, name in enumerate(("sp_xl", "sp_xm", "sp_xh", "sp_code", "sp_w", "sp_h", "sp_ll", "sp_lh", "sp_dbl")):
        ram2.append((name, list(sp[i * n:(i + 1) * n])))
    base = (RACER_CURVE_RAM + len(lo) + len(hi) + 255) & ~255
    blob = bytearray(lo + hi) + bytes(base - RACER_CURVE_RAM - len(lo) - len(hi))
    for name, vals in ram2:
        lines.append(f"{name:<8}= ${RACER_CURVE_RAM + len(blob):04X}")
        blob += bytes(v & 0xFF for v in vals)
    assert RACER_CURVE_RAM + len(blob) <= 0xFF00
    (BUILD / "racer_curves.bin").write_bytes(bytes(blob))
    lines += [f"CURVE_RAM = ${RACER_CURVE_RAM:04X}", f"cq_lo    = ${RACER_CURVE_RAM:04X}",
              f"cq_hi    = ${RACER_CURVE_RAM + len(lo):04X}"]
    path.write_text("\n".join(lines) + "\n", newline="\n")


EXTRAS = {}                         # demo -> more generated include files (none)


def assemble(demo):
    obj = BUILD / f"{demo}.o"
    prg = BUILD / f"{demo}.prg"
    defs = [x for d in os.environ.get("VICX_DEMO_DEFS", "").split() for x in ("-D", d)]
    run([Path(CC65) / "ca65", "-g", *defs, "-I", REPO / "include", "-I", HERE / "lib", "-I", BUILD / demo,
         "-o", obj, HERE / f"{demo}.s"])
    cfg = HERE / "lib" / f"{demo}.cfg"           # a demo can have its own layout
    if not cfg.exists():
        cfg = HERE / "lib" / "demo.cfg"
    run([Path(CC65) / "ld65", "-C", cfg, "-Ln", BUILD / f"{demo}.lbl", "-o", prg, obj])
    return prg


def mgl(demo):
    """build/<demo>.mgl: a MiSTer launcher that loads the C64X core, then
    <demo>.reu into the REU and <demo>.prg, from games/C64X/vicx-demos; the
    demo finds its data already in XRAM and starts at once."""
    (BUILD / f"{demo}.mgl").write_text(
        "<mistergamedescription>\n"
        "  <rbf>_Computer/C64X</rbf>\n"
        f'  <file delay="2" type="f" index="1" path="vicx-demos/{demo}.reu"/>\n'
        f'  <file delay="4" type="f" index="1" path="vicx-demos/{demo}.prg"/>\n'
        "</mistergamedescription>\n", newline="\n")


def disk(demo, prg):
    """build/<demo>.d64 (or .d81 when the data needs more than a 1541 disk):
    the PRG first, so it autostarts, then the data file."""
    dat = BUILD / f"{demo}.dat"
    kind = "d64" if prg.stat().st_size + dat.stat().st_size < D64_BYTES - 2048 else "d81"
    image = BUILD / f"{demo}.{kind}"
    for old in (BUILD / f"{demo}.d64", BUILD / f"{demo}.d81"):
        old.unlink(missing_ok=True)
    if kind == "d64":
        # the data file's sectors ~122 ms apart, what the fast loader needs
        # between two (tools/d64write.py); the 1581 reads whole tracks
        d64write.write(image, f"VIC-X {demo.upper()}", "VX",
                       [(demo.upper(), "prg", prg.read_bytes(), 10),
                        (f"{demo.upper()}.DAT", "seq", dat.read_bytes(), "122ms")])
        return image
    env = dict(os.environ)
    env["PATH"] = DLLDIR + os.pathsep + env.get("PATH", "")
    run([C1541, "-format", f"vic-x {demo},vx", kind, image,
         "-write", prg, demo, "-write", dat, f"{demo}.dat,s"], stdout=subprocess.DEVNULL, env=env)
    return image


def check(demo, prg, cycles, ntsc=False):
    shot = BUILD / f"{demo}-check{'-ntsc' if ntsc else ''}.png"
    env = dict(os.environ)
    env["PATH"] = DLLDIR + os.pathsep + env.get("PATH", "")
    data = Path(X64SC).parents[2] / "data"
    cmd = [X64SC, "-default", "-warp", "-sounddev", "dummy", "-autostartprgmode", "1",
           "-directory", data, "-vicx", "-reu", "-reusize", "2048",
           "-reuimage", BUILD / f"{demo}.reu", "-limitcycles", str(cycles),
           "-exitscreenshot", shot, "-autostart", prg]
    if ntsc:
        cmd[2:2] = ["-ntsc"]          # after -default, which would reset it
    subprocess.run([str(c) for c in cmd], env=env, capture_output=True, cwd=BUILD, timeout=600)
    return shot


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("demos", nargs="*", help="what to build (default: racer, the only one)")
    ap.add_argument("--check", action="store_true", help="run it headless and save a screenshot")
    ap.add_argument("--cycles", type=int, default=12000000, help="cycles to run for --check")
    ap.add_argument("--ntsc", action="store_true", help="run --check as an NTSC machine")
    ap.add_argument("--skip-art", action="store_true", help="reuse the generated art in build/")
    args = ap.parse_args()

    BUILD.mkdir(exist_ok=True)
    if not args.skip_art:
        make_assets()
    for demo in args.demos or DEMOS:
        used = pack(demo, DEMOS[demo])
        prg = assemble(demo)
        image = disk(demo, prg)
        mgl(demo)
        print(f"{demo}: {prg.name}, {prg.stat().st_size} bytes; {demo}.reu uses {used} bytes; "
              f"{image.name} with {(BUILD / f'{demo}.dat').stat().st_size} bytes of packed data")
        if args.check:
            print(f"  screenshot: {check(demo, prg, args.cycles, args.ntsc)}")


if __name__ == "__main__":
    main()
