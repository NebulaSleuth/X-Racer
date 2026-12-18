# X-Racer

A pseudo-3D road racer for the Commodore 64 with VIC-X: a road that curves
and climbs hills to the horizon over the whole visible frame, drawn a
raster line at a time, light and dark stripes for speed, sky and mountains
scrolling in the curves, rival cars and roadside objects at eight sizes,
four stages (coast, desert, snow, dusk) with palette fades at the
checkpoints, weather, a timer, nine songs, and a networked race for 2-4
players. It runs at 25 frames a second on the 1 MHz CPU.

X-Racer needs VIC-X, the VIC-II replacement with tile layers, 4-bit
sprites, a DMA blitter and XRAM (an REU of 2 MB or more): see
[VIC-X](https://github.com/NebulaSleuth/VIC-X) for the hardware and its
spec. It runs in the VICE fork with VIC-X (`x64sc -vicx`), on a MiSTer
with the C64X core, and on an Ultimate (U64, C64 Ultimate) with the VIC-X
core. The files the build needs from VIC-X come from the kit (see
Building).

It was written as the `racer` demo in the VIC-X repo and moved here with
its history.

## Playing

The game drives itself (PRESS FIRE flashes); fire on the
joystick in port 2, or space, starts a game. Fire or up accelerates,
down brakes, left and right steer; the keys A and D steer, W or space
accelerate and S brakes. Sixty seconds on the clock; each checkpoint
(four a lap, one at the start of each stage) adds 35. On the grass the
car slows down; a rival car hit halves the speed and pushes the car
aside; a roadside object hit spins it. At 0, TIME UP, and it drives itself
again. Nitro: tap fire twice, or press N; 3 charges a game and one more at
each checkpoint. The weather (rain or snow, a wet road, oil and ice)
changes the grip. A jump scores 100; a long one, BIG AIR, 1000 and 500
more for each fifth of a second longer in the air (5000 at most), shown on
the message. OPTIONS on the menu sets MUSIC, TURBO, VOLUME and
GHOST (off by default; on, the best game drives again as a ghost in the
next game from its stage). The course (`RACER_STAGES` in `src/build.py`) is 52 segments of a
curve, a slope (rounded off into a grade for each 1024-unit block) and
a kind of roadside object, a lap of 262,144 units.

MULTIPLAYER (on the menu) has JOIN RACE, HIGH SCORES and BACK. JOIN
RACE goes to the Relay's lobby for the game `RACR` (2-4 players:
a countdown once two are in, at once with four; RUN/STOP leaves). Each
C64 runs the whole race in lockstep, 25 steps a second, from the
relay's rows of sticks; a race is 2 laps from a 2x2 grid, with the
stage's weather. The seven cars and trucks of the traffic are shared out
among the cars a player drives (not the Relay's bots), each coming back
ahead of its own car once no player can see it, so a player far ahead
of the others still meets as much of it as in a game alone. The finish says the points: 1 for the race and 3 for each car placed
behind (1 for a car the Relay's bot drives), so a win over three cars is
10 and over one is 4, and a small race is worth no more than a big one
(a car still racing when the race ends, 30 s after the first, is placed
by distance). The relay records them with a podium count for registered
names. HIGH SCORES is the relay's first page for `RACR`
(QUERY), ranked by points. NAME on the menu is typed once and saved,
with the relay's token for it, as `VICX.ID` (16 bytes: the name, then
the token) at the first drive root that takes it (`/SD`, `/Usb0`,
`/Usb1`, else the game's folder), so every VIC-X game joins under the
same name. A new NAME renames the profile (its scores go with
it) when the name is free; without the relay a registered name stays.

The network race needs the Relay, a separate server:
[Relay](https://github.com/NebulaSleuth/Relay). The game finds it at the
address built in (see Building); nothing of the Relay is in this repo.
It speaks the Relay's protocol version 4: HELLO, REGISTER, RENAME and
QUERY end with the cookie from the relay's last CHALLENGE (its check
that the sender is at its address), and a CHALLENGE is answered by
sending the request again with the new cookie.

Until the Relay answers, the lobby shows what is going on, with the
relay's address under it: TURN UCI ON (the command interface is off),
CONNECTING (and the try, 2 or 3, while the socket opens and the host's
name is looked up), CANNOT CONNECT (the socket did not open; the
Ultimate's own status on the last line), JOINING RELAY, then NO REPLY
and the seconds once the relay has said nothing for 5 s. The first
answer from the relay
replaces them with the lobby. In a race, every C64 waits for the relay's
steps; if none come for 10 s (the relay restarted, or the network went),
the race is given up: MULTIPLAYER's lines, with RELAY LOST on the last
until the next JOIN RACE.

`VICX.RLY` changes the relay without a new build. It is a plain text file
holding one line, `host[:port]`: for example `192.168.1.200` or
`arena.nebulasleuth.com:6465`. Make it in Notepad and put it where
`VICX.ID` is looked for: the root of `/SD`, `/Usb0` or `/Usb1`, else the
Ultimate's home folder. Every VIC-X game reads it once at the start. The
host is 1-63 characters, and the port is 1-65535, with the built-in port
if it's left out. A missing or malformed file means the built-in relay.

## Building

Clone with the kit: `git clone --recursive`, or `git submodule update --init`
after a plain clone. `kit/` is [vicx-kit](https://github.com/NebulaSleuth/vicx-kit),
the VIC-X games' shared start-up, loader, hardware headers and build tools.

Needs Python 3 with numpy and Pillow (`tools/racer_spin.py` turns the
car's spin pictures into sprite frames) and cc65 (`ca65`, `ld65`). From `src/`:

    python build.py                 # art, REU image, PRG, disk image, into src/build/
    python build.py --check         # also take a headless screenshot (build/racer-check.png)
    python build.py --check --ntsc  # the screenshot on an NTSC machine
    python build.py --skip-art      # reuse the generated art in build/

The toolchain is found through environment variables:

| Variable | What | Default |
|----------|------|---------|
| `VICX_CC65` | the folder with `ca65` and `ld65` | `D:\Repos\TimeWarrior\tools\cc65\bin` |
| `VICX_X64SC` | the VICE fork's headless `x64sc` (for `--check`) | `D:\Repos\vice-vicx\vice\build-headless\src\x64sc.exe` |
| `VICX_C1541` | VICE's `c1541` (only for a D81, which the racer does not need) | `D:\Repos\vice-vicx\vice\build-headless\src\c1541.exe` |
| `VICX_DLLDIR` | the msys2 DLL folder for VICE | `C:\msys64\ucrt64\bin` |
| `VICX_DEMO_DEFS` | `ca65` symbols for the test builds in `src/racer.s`'s header | none |

The network race is set at build time: `RACER_RELAY` (the Relay's
`host:port`, default `arena.nebulasleuth.com:6465`), `RACER_NAME` (default `C64`),
`RACER_GROUP` and `RACER_TOKEN` (16 hex digits; none: a guest).

All of the art (the road, the sky and mountains, the cars, the roadside
objects at eight sizes, four stages' colours, the panels) is drawn by
`tools/gen_racer.py` at build time, from shapes with fixed seeds. The
player car's spin views are pictures in `src/art/racer_spin/`, made from
the hand-drawn car by an image model with `tools/racer_spin_nb.py` (needs
`GEMINI_API_KEY`; only to remake them, not to build). The music is
`src/music/racer*.mus`, turned into SID register frames by
`kit/vicxkit/sound/sidplay.py`; the INFORMATION pages are `src/racer_info.txt`.

## Running

In the VICE fork with VIC-X:

    x64sc -vicx -reu -reusize 2048 -reuimage build/racer.reu build/racer.prg

or from its disk image, where the game loads its own data into XRAM (with
its fast loader on a 1541, about 43 s in VICE; through the KERNAL
elsewhere, about 3 minutes):

    x64sc -vicx -reu -reusize 2048 build/racer.d64

On a MiSTer, `build/racer.mgl` loads the C64X core, then `racer.reu` into
the REU and `racer.prg`, from `games/C64X/vicx-demos/`; put the `.mgl` in a
folder whose name starts with `_`. On an Ultimate, copy `build/racer.reu`
next to the PRG or D64 on a USB stick, turn the REU on (2 MB or more) and
the Command Interface on: the game loads the REU image itself through UCI.

## How it works

How the road is drawn: layer 1 is one picture of a straight road in
perspective, 4-bit 8x8 tiles in a 2048x256 map (126 tiles, 4 KB): row r
(0-160) is the road at depth row r, the asphalt 1.5 r pixels each side;
the right half is the same tiles in palette bank 2, the dark stripe.
The screen below the horizon is cut into entries of one to three raster
lines, and for each a raster IRQ on the line before it writes three
bytes through port 1: scroll X low and high (the road's centre: the
curves, where the car is across the road, and which half, the stripe)
and scroll Y low (which depth row shows there; on a hill the rows go by
faster or slower than one a line). VIC-X latches the layer setup at the
start of each line, so the writes show from the next. The main program
computes the next frame's entries into a second buffer: from the
bottom of the window up, the depth row falls by the step of each
stretch of road in view, and the road's centre follows the curves in
perspective. The hills: every 1024-unit block of the lap has a grade
(`racer_grades` in `src/build.py`: the segments' slopes times 2.5, averaged
over five blocks, twice, so a hill's foot and crest are round; up to 44,
11%), and a stretch of
one grade is a plane. Seen from the camera a plane's depth rows go by
evenly, 256 / H rows a line, H the camera's height over that plane (256
over the road it stands on); a bend of d in the grade z units ahead
changes H by d z / 256. So a rise ahead takes more lines and stands up
over the horizon, a dip shows the road climbing out of it, and past a
crest H comes to nothing and the road beyond is hidden: no lines are
spent on it, and what falls away below the line of sight is paid off
by the road rising again before that shows, so the far road stands on
the crest line as narrow as it is that far away (objects in the hidden
rows are not drawn). With one-line entries every block is a plane; with two
and three lines the planes are two blocks long (four from 8192 units
on), about 300 cycles each
to work out and as many where the entries cross into it (an earlier
version gave each segment a depth step for its slope whatever the
distance, and the slopes jumped from one segment to the next: the hills
came suddenly however the jump was spread). In a segment of constant curve the road's
offset is a + b z + c z * z at distance z, which on the screen, in the
depth row r = 65536 / z, is A / r + B r + C: A / r comes from a table for
each of nine curve levels, B r + C is a running sum, and where a segment
ends a few multiplications keep the road and its direction continuous.
So a curve far ahead already swings the road's far end aside and grows
as it comes (a first version bent the road by a fixed amount a screen
line, as some arcade racers did; a curve then showed only in the last
second before it and seemed to switch on). Near the horizon a curve
moves the road sideways faster than the road is wide, and entries three
lines tall would no longer touch, so there (above depth row 22) an
entry's centre moves at most r pixels from the one below it: the far
road stays one piece and bends a little less. The sky (layer 0, 8-bit tiles)
scrolls sideways with the curves and puts its horizon where a level
road would end: it sinks on a climb, rises on a descent, and its ground
shows over a crest. Rival cars and roadside objects (eight kinds) are 4-bit sprites in
their own palette banks, pre-drawn at eight sizes from 8 to 64 pixels
(41 KB in XRAM, `tools/gen_racer.py`; each kind keeps its
size against the others: a palm 2.4 cars tall, a bush lower than a car); an object that changes size
gets the new one copied by DMA into the spare of its two 2 KB VRAM
slots, and its entry points there in the next table. The player's car
is entries 7 and 8; a nearby object belongs to a collision group the
car hits, so a pair in the collision list is a crash. The sprite table
goes out from a raster IRQ below the window, in the same frame as the
step's entries.

Frame budget (PAL at 1 MHz, measured in VICE with the test builds in
`src/racer.s`'s header). A frame is 312 lines of 63 cycles, 19,656 cycles;
the demo runs a step every two frames, 39,312 cycles:

| Work | Cycles a step |
|------|---------------|
| road IRQs: about 53 entries of three lines, about 91 cycles each, every frame | 9,600 (24%) |
| IRQ A: the sky's scroll, a frame of music, the hand-over, every frame | 1,400 (4%) |
| the next road: about 150 cycles an entry, and the segments' joins, the limit near the horizon | 9,800 (25%) |
| rival cars and roadside objects: distance, depth row, entry, place, size, pattern copies, the sorted table | 7,800 (20%); 16,600 at most |
| the visible segments (regions) | 1,900 (5%) |
| text, the track, the game, input, collisions | 2,600 (7%) |
| in all, on average | about 33,200 (84%) |

Steps over most of a lap: 95% take two frames, the rest three (a climb,
where the road reaches the top of the window, with many objects in
view), so the readout says FPS 25 and now and then 24. The entry's
height follows the CPU (`adapt`): two lines to start with, three as
soon as a step overruns (at 1 MHz it settles there), and one line less
after 16 steps in a row that ended within their first frame. On an
Ultimate the game turns the turbo on by itself when the Turbo Control
setting is "U64 Turbo Registers" (`$D031`) or "TurboEnable Bit"
(`$D030`), and the road comes down to one-line entries there (seen on
the C64U); the steps a second in turbo have not been measured, and
VICE has no turbo. On NTSC (263 lines of 65 cycles) it
reads FPS 28 of 30. A build without the maths unit and X8 (`RACER_V1`)
reads FPS 18: badlines take their cycles, and the road's IRQs move the
VIC-II's Y scroll so that none falls inside the road (a badline holds
the CPU for 40 cycles, and an entry written late is a wrong line).

Raster splits and the CPU: a raster IRQ costs about 90 cycles of an
entry (7 to enter, the time to finish an instruction, saving two
registers, the address and three bytes through port 1, the next line,
the acknowledge, the return), so a write every line (63 cycles) is
impossible with IRQs, and with three-line entries it is still a quarter
of the CPU. Waiting for the lines in one IRQ instead (the first
version) held the CPU for the whole road, 160 lines, 51% of every
frame, and the demo ran at 12 frames a second. A raster-triggered DMA
list (a "copper": at line N copy these bytes from VRAM to the layer
setup) would take all of that off the CPU: the IRQ chain's 9,600 cycles
a step, the care around DMA that halts the CPU (the sprite table goes
out from an IRQ so that it never delays an entry), and the badline
workaround without X8. It would also make one-line entries (the
smoothest road) cost nothing per line, where on the CPU they double the
IRQs. The work that is left (about 21,000 cycles a step) is a frame's
worth, so with a copper a 1 MHz C64 would be close to 50 steps a
second.

## License

GPL-3.0-or-later, see [LICENSE](LICENSE). Copyright (C) 2026 Michael Hartman.
