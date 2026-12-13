# X-Racer: handoff

Status as of 2026-12-12 (commit `4b96278`). For how the game plays, how to
build it and how the road is drawn, see [README.md](README.md); this file
says where the project stands and what is left.

## State

The game is feature-complete. There are no TODO or FIXME markers in `src/`
or `tools/`, and the working tree is clean and pushed.

- **Single player:** the pseudo-3D road with curves, hills, crests and
  jumps; four stages (coast, desert, snow, dusk) with palette fades at
  the checkpoints; weather (rain and snow as sprite drops, wet roads, oil
  and ice); traffic (cars and box trucks, some changing lanes); nitro;
  the timer and checkpoints; a score and a best; a ghost of the best game
  (off by default); nine songs.
- **Menu:** START GAME, MULTIPLAYER, OPTIONS (MUSIC, TURBO, VOLUME, GHOST),
  INFORMATION (ten pages, `src/racer_info.txt`), NAME.
- **Multiplayer:** 2-4 players in lockstep through the Relay over the
  Ultimate's command interface (UCI): a lobby, 2 laps from a 2x2 grid,
  weather, points by place (10, 6, 4, 3), a checksum of the cars sent to
  the Relay, HIGH SCORES (the Relay's ranking), and the player's name
  saved as `VICX.ID` and registered with the Relay.
- **Speed:** 25 frames a second on PAL at 1 MHz (now and then 24), about
  28 of 30 on NTSC. In the Ultimate's turbo the road uses one-line
  entries.
- **Repo:** moved out of the VIC-X repo with its history (93 commits,
  2026-12-02 to 12-12). It builds against
  [vicx-kit](https://github.com/NebulaSleuth/vicx-kit) as the `kit/`
  submodule (v0.1.0).

## What was checked, and where

| Where | What |
|-------|------|
| VICE fork (`x64sc -vicx`) | everything; the headless check screenshot (`build.py --check`, PAL and NTSC); the race checksum identical on PAL and NTSC for a scripted 4-car race (`RACER_SUM`) |
| C64 Ultimate (C64U) | the game in turbo (turbo turns on by itself through `$D031`/`$D030`); the menus; `VICX.ID` saved to and read back from `/SD`; a 2-lap network race against the Relay's bot (5765 steps) |
| MiSTer (C64X core) | the build makes `racer.mgl`; no test on a MiSTer is recorded in the history |

## Open questions

1. **A race between real players.** The network race has run against the
   Relay's bot, not between two or more real C64s. A 3- or 4-player race
   on real hardware is the main thing left to check.
2. **Losing the Relay.** Without UCI or a network the lobby says why. What
   happens when the Relay goes away in the middle of a race has not been
   tried.
3. **MiSTer.** Whether the game runs on the C64X core, and how fast.
4. **The disk image on real drives.** The fast loader's 43 s was measured
   in VICE; loading from a `.d64` on real hardware has not been timed.

## Release checklist

- [x] Set `RACER_RELAY` to the public Relay's `host:port`: the default
      is now `arena.nebulasleuth.com:6465`, and a `VICX.RLY` file on the
      Ultimate overrides it without a new build (see README).
- [x] Build from a clean clone (`git clone --recursive`, then
      `python build.py` in `src/`) with the `VICX_*` variables set, so the
      `D:\Repos\...` defaults are not relied on. Done 2026-12-12 at
      `b5cf3a9`: the kit came from GitHub at v0.1.0, `racer.prg`, `.reu`
      and `.d64` were byte-identical to the working tree's, and
      `build.py --check` showed the menu.
- [ ] Tag `v1.0` and attach `src/build/racer.prg`, `racer.reu`,
      `racer.d64` and `racer.mgl` (`src/build/` is git-ignored).
- [x] Pin the `kit` submodule to a tagged vicx-kit release: it is at
      `c8a88e8`, the commit vicx-kit's `v0.1.0` tag names on GitHub.

## Where things are

| Path | What |
|------|------|
| `src/racer.s` | the whole game, about 11,000 lines of 6502 (ca65); its header lists the test-build symbols (`RACER_PLAY`, `RACER_SUM`, `RACER_MP`, `RACER_NET`, ...) |
| `src/build.py` | the build: art, the course (`RACER_STAGES`), tables, REU image, PRG, D64, MGL; the network settings |
| `tools/gen_racer.py` | draws all the art from shapes with fixed seeds |
| `tools/racer_spin.py`, `tools/racer_spin_nb.py` | the player car's spin views (the second remakes the pictures with an image model; not needed to build) |
| `src/music/*.mus` | the nine songs |
| `src/racer_info.txt` | the INFORMATION pages and the hint bar |
| `kit/` | vicx-kit: start-up, loader, hardware headers, build tools |

The commit messages are detailed: most say what was measured or checked
and on what, so `git log` is the best record of why the code is the way
it is.
