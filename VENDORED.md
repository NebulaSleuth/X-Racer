# Vendored from VIC-X

These files are copied byte for byte from
[VIC-X](https://github.com/NebulaSleuth/VIC-X), branch
`claude/racer-demo-0a9051`, commit `6d0c5b8464d2531bacf81766918aa5bb02695d28`. To update one, copy it again
from VIC-X by hand and rebuild.

| File here | VIC-X path | VIC-X commit |
|-----------|------------|--------------|
| `include/vicx.inc` | `include/vicx.inc` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `include/vicxlib.inc` | `include/vicxlib.inc` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `src/lib/demo.inc` | `demos/lib/demo.inc` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `src/lib/uci.inc` | `demos/lib/uci.inc` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `src/lib/fastload.inc` | `demos/lib/fastload.inc` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `src/music/instruments.txt` | `demos/music/instruments.txt` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `tools/lzpack.py` | `tools/lzpack.py` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `tools/d64write.py` | `tools/d64write.py` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `tools/png2vicx.py` | `tools/png2vicx.py` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `tools/pngio.py` | `tools/pngio.py` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `tools/gen_art.py` | `tools/gen_art.py` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `tools/sound/sidplay.py` | `tools/sound/sidplay.py` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `tools/sound/musfmt.py` | `tools/sound/musfmt.py` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |
| `LICENSE` | `LICENSE` | `6d0c5b8464d2531bacf81766918aa5bb02695d28` |

`src/build.py` is VIC-X's `demos/build.py` at the same commit, trimmed to
the racer (the other demos' assets, tables and art steps taken out); it
builds the same PRG, REU image and D64.
