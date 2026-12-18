; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; racer.s - Racer: a pseudo-3D road racer on a 1 MHz 6510.
;
; The whole visible frame is the screen (the wide window: 384x272 on PAL,
; 384x223 on NTSC).  The road is drawn the way the arcade racers drew it:
; one picture of a straight road in perspective, shown a raster line at a
; time with its own scroll.
;
;   Layer 1 (the road) is a 4-bit tile map, 2048x256 pixels: row r (0-160)
;   is the road at depth row r, the asphalt 1.5 r pixels each side of
;   x = 512; the left 1024 pixels in palette bank 1 (the light stripe), the
;   right 1024 the same tiles in bank 2 (the dark stripe).  For each "entry"
;   (one to three raster lines, see adapt) the demo writes scroll X (where
;   the road's centre is: the curve, the car's place on the road, which
;   stripe) and the low byte of scroll Y (which depth row: flat road,
;   hills).  VIC-X latches the layer setup at the start of each line, so a
;   write made during a line shows from the next one.
;   Layer 0 (sky, mountains, hills) is an 8-bit tile map, 512x256, behind
;   the road, scrolled sideways in the curves; its horizon is where a
;   level road would end, so it sinks on a climb and rises on a descent.
;
; The interrupts: IRQ A once a frame (PAL: line 300, below the window;
; NTSC: above it) sends a finished step's sprite table, takes its entries,
; turns layer 1 off for the sky, sets the sky's scroll and plays a frame of
; music; then a raster IRQ on the line before each entry writes its three
; bytes through port 1 and asks for the next entry's line.  At 1 MHz that
; is about 90 cycles of every entry's 189 (three lines); a raster IRQ for
; every line could not be done at all (its entry, writes and exit take more
; than a line's 63 cycles).  The frame budget is in README.md.
;
; The main program computes the next set of entries (into the other buffer)
; from the track: segments with a curve, a slope and roadside objects, and
; a grade for each 1024-unit block, the slopes rounded off (tables.inc,
; from build.py).  The road in view is cut into regions, stretches of one
; curve and one grade: each has its curve (one of nine levels; the road's
; centre follows it in perspective, see compute) and its depth step, how
; many depth rows an entry moves on (the hills: a plane seen from the
; camera, see regions).  Roadside objects and the rival cars are
; sprites of the sprite engine at eight pre-drawn sizes (4-bit, in XRAM);
; when an object's size changes, its new size is copied by DMA into the
; spare one of its two VRAM slots and the entry points there.  The player
; hits them through the collision list.  Text is 8x8 blits into 64x8
; sprites, as in the shooter.  The maths unit (v2, X6) divides and
; multiplies where the build has it; without X8 (no badlines) the road's
; IRQs move the VIC-II's Y scroll so that no badline falls in the road.
;
; Stages: four, a palette each (coast, desert, snow, dusk): at each
; checkpoint the road and sky colours fade to the next stage's over 16
; steps, copied from XRAM.  The timer gains time at each checkpoint; at 0,
; TIME UP and back to the demo, which drives itself.  Joystick in port 2
; (fire or up: accelerate, down: brake), or the keys A and D (steer), W or
; space (accelerate) and S (brake).  Nitro: fire tapped twice (let go,
; press again at once) or N; NOS on the HUD shows the charges (3 a game,
; one more a checkpoint).  P pauses (the picture stays) and goes on.
; RUN/STOP asks QUIT GAME? Y/N (Y: back to the menu).
;
; Test builds (VICX_DEMO_DEFS; the exit code comes through VICE's
; -debugcart):
;   RACER_STAGE=n   a game from stage n (0-3), its colours
;   RACER_DRY       no weather
;   RACER_TUP=n     with RACER_PLAY: the clock n s at most (TIME UP, the best score)
;   RACER_MP=n      with RACER_PLAY: a race of n cars (2-4), the rest bots
;   RACER_LAPS=n    a race's laps (2); RACER_SUM=t: the cars' checksum at tick t
;                   is the exit code (-debugcart; bit 7 set: 1 is VICE's timeout)
;   RACER_PSPIN=n   a race's other cars drawn at spin count n (their views)
;   RACER_DET       with RACER_PLAY: no autopilot steering (the same sticks
;                   each tick: PAL and NTSC, a game and its ghost, must agree)
;   RACER_GHOST     with RACER_TUP: a game again at once after a best (its ghost);
;                   with RACER_NOS: nitro only in the first
;   RACER_QUIT      with RACER_PLAY: RUN/STOP at a game's steps 80, 120, 160, Y at 200
;   RACER_NOS       with RACER_PLAY: nitro whenever a charge is left, at the top
;   RACER_PLAY      a game at once, driven by the autopilot (=2: into the
;                   traffic, =3: on the grass among the roadside objects)
;   RACER_SPIN      a spin every 150 frames, each the other way
;   RACER_POS=n     the run starts at block n of the lap's 256
;   RACER_TURBO=n   with RACER_EH=1, turbo's road at 1 MHz: the game stops
;                   at step n (t_frz) and the road IRQs write every third
;                   entry, a different third each frame, so three frames
;                   in a row hold every line as turbo shows it
;   RACER_STEP      exit code: the most cycles a step of steps 64-4095
;                   took, interrupts and all, / 256 (=2: the steps that
;                   took three frames or more; =3: those / 16)
;   RACER_PROF=n    exit code: the cycles call n of the main loop (PCALL)
;                   takes, interrupts off, averaged, / 128; with RACER_PMAX
;                   the most of steps 64-4095, / 256
;   RACER_V1        ignores CAP_FEAT2 (badlines on, the maths in software)
;   RACER_EH=n      entries of n lines, fixed (no adapt): to compare the
;                   road's steps (1 at 1 MHz: the IRQs cannot keep up)

NEED_XRAM_MB = 2
NEED_FEAT    = VICX_FEAT_TILES | VICX_FEAT_SPRITES | VICX_FEAT_BLITTER | VICX_FEAT_WINDOWS
HUDTXT       = $AA00                ; the text sprites' characters (7 x 8)
HUDSHN       = $AA40                ; what they show
CPU_TEXT     = HUDTXT + 7 * 8       ; the kit's "FPS nn": shown nowhere (text
                                    ; sprite 2 shows nitro's charges)
.if .defined(RACER_STEP) || .defined(RACER_PROF) || .defined(RACER_TURBO) || .defined(RACER_SPIN)
TIMING       = 1                    ; (the timing test builds: no HIGH SCORES)
LD_IN        = $5700                ; (a test build is longer; it gets its
LD_OUT       = $6500                ; data from the REU image, not the disk)
.else
TIMING       = 0
LD_IN        = $5700                ; the loader's buffer, above this program
LD_OUT       = $6100                ; (to $80FF: the variables are from $8100)
.endif
LD_IN_PACKMAX = 1                   ; the loader checks LD_IN + DATA_PACKMAX <= LD_OUT
.include "kit.inc"
.include "assets.inc"
.include "tables.inc"
.include "racer_gen.inc"
.macro SCR str
  .repeat .strlen(str), I
    .if .strat(str, I) >= 64
      .byte .strat(str, I) - 64
    .else
      .byte .strat(str, I)
    .endif
  .endrepeat
.endmacro
.assert <blk_g = 0 && <blk_run = 0 && <blk_g2 = 0 && <blk_run2 = 0 && <blk_g4 = 0 && <blk_run4 = 0, error, "the block tables are not on pages"
.import __BSS_RUN__, __BSS_SIZE__
.import __WXCODE_LOAD__, __WXCODE_RUN__, __WXCODE_SIZE__
.import __MPCODE_LOAD__, __MPCODE_RUN__, __MPCODE_SIZE__

; --- VRAM -------------------------------------------------------------------
ROAD_TILES_V = $00000           ; 4-bit 8x8
ROAD_MAP_V   = $01400           ; 256 x 32 entries
SKY_TILES_V  = $05400           ; 8-bit 8x8
SKY_MAP_V    = $0B000           ; 64 x 32 entries
FONT_V       = $0C000           ; 64 glyphs, 8x8 8-bit
HUD_V        = $0D000           ; seven text patterns, 64x8 8-bit
CAR_V        = $0E000           ; the player's car, three 64x64 4-bit
OBJ_V        = $10000           ; two 2 KB slots an object, to $20000
.assert ROAD_TILES_LEN <= ROAD_MAP_V - ROAD_TILES_V, error, "road tiles too long"
.assert ROAD_MAP_LEN = 256 * 32 * 2, error, "the road map is not 256 x 32"
.assert SKY_TILES_LEN <= SKY_MAP_V - SKY_TILES_V, error, "sky tiles too long"
.assert SKY_MAP_LEN = 64 * 32 * 2, error, "the sky map is not 64 x 32"
.assert CAR_LEN = 3 * 2048, error, "three car patterns"
FLAGS_V = $0AC00                ; the winner's flags, two 32x32 4-bit frames:
P_FLAGS = FLAGS_V / 32          ; after the sky's tiles, before its map
.assert SKY_TILES_V + SKY_TILES_LEN <= FLAGS_V, error, "the sky's tiles reach the flags"
.assert FLAGS_LEN = 1024 .and FLAGS_V + FLAGS_LEN <= SKY_MAP_V, error, "the flags: two frames before the sky's map"

P_CAR0  = CAR_V / 32            ; going straight, left half
P_CARL  = CAR_V / 32 + 64       ; turning left: left half
P_CARR  = CAR_V / 32 + 128      ;               right half
FONT4_V = $0F800                ; the menu's font: 64 glyphs, 8x8 4-bit, to $10000
WX_V    = FONT4_V               ; in a game: the falling weather's pattern
BOLT_V  = $0DE00                ; lightning's bolt, 16x64 4-bit (after the HUD)
P_BOLT  = BOLT_V / 32
P_WX    = WX_V / 32
SHADOW_V = FONT_V + 33 * 64     ; the car's shadow, 64x8 8-bit: the HUD font's
P_SHADOW = SHADOW_V / 32        ; glyphs 33-40 (!"#$%&'(, never shown)
LBL_V   = $0FE00                ; in a game: the SCORE label, 64x8 8-bit (the
P_LBL   = LBL_V / 32            ; menu font's last 512 bytes; the weather's
                                ; patterns end at $FE00)
FONTX   = $1F0000               ; (XRAM) the font's copy, for the menu again
PANEL_V = $1D000                ; the menu's panel: objects 13-15's slots
P_PANEL = PANEL_V / 32
OMENU   = 12                    ; objects in the demo behind the menu
BAR_V   = $1C000                ; the hint bar: object 12's slots, four 64x32 4-bit
P_BAR   = BAR_V / 32
TBUF    = LD_IN                 ; a page or a hint from XRAM (free once loaded)

; --- C64 RAM (under BASIC; the program runs with $01 = $35) ------------------
EXL0    = $A000                 ; entry tables, two buffers: scroll X low,
EXH0    = $A100                 ; scroll X high (bit 2: the dark copy),
EYL0    = $A200                 ; scroll Y low
EXL1    = $A300
EXH1    = $A400
EYL1    = $A500
YK      = $A600                 ; each entry's first window line, low byte
STR     = $A700                 ; stripe: 4 where bit 6 of the index is set
STR0    = $A800                 ; zeros (no stripes near the horizon)
rbuf    = $A900                 ; a network reply (256)
ring    = $AA80                 ; the steps' rows (RING * 4: to $AB7F)
tag     = $AB80                 ; the step each ring slot holds (RING)
cbuf    = $ABC0                 ; a command (40: a version 4 HELLO, 38)
sbuf    = $ABE8                 ; a reply's status (16, to $ABF7)
mtxt    = $FE00                 ; the menu's lines (80; under the KERNAL,
mshown  = $FE50                 ; after the curve tables), as drawn on the
mlob    = $FEA0                 ; panel, the lobby's lines: to $FEEF
.assert sp_dbl + 64 <= mtxt, error, "the tables under the KERNAL reach the menu's lines"
.assert RING * 4 = 256 .and RING = 64, error, "ring, tag: their places"
.assert <stpar = 0, error, "stpar (tables.inc) is not page aligned"
SPRTAB0 = $AC00                 ; the sprite table, two buffers of 96
SPRTAB1 = $AF00                 ; entries, sent each step by the last road IRQ
                                ; ($B200-$BFFF: the weather's code)
CHARS   = $C000                 ; screen codes $00-$3F from the character ROM

; --- sprite entries -------------------------------------------------------------
NTEXT   = 7                     ; text 0-6
S_MSG   = 4                     ; and 5: the message, double width
S_PANEL = 7                     ; 7-12: the menu's panel (behind the text)
S_CAR   = 13                    ; and 14: the player's car
S_OBJ   = 15                    ; objects, nearest first
NOBJ    = 16
NRIV    = 7                     ; objects 0-6 are the traffic (cars, trucks)
S_BOLT  = S_OBJ + NOBJ          ; 31: lightning's bolt (behind the rest)
S_SHADOW = S_BOLT + 1           ; 32: the car's shadow in a jump
S_DROP  = S_SHADOW + 1          ; 33-: the weather's drops, as many as the
NDROP   = 63                    ; chip has entries for (dmax; the C64U: 31)
NSPR    = S_DROP + NDROP        ; 96: the table's room

G_PLAYER = %0001
G_CAR    = %0010
G_SCEN   = %0100

JOY_UP    = 1
JOY_DOWN  = 2
JOY_LEFT  = 4
JOY_RIGHT = 8
JOY_FIRE  = 16

HUD_BG  = 254
HUD_FG  = 255
ORDER   = (3 << VICX_ORDER_SPR) | (1 << VICX_ORDER_L0) | (2 << VICX_ORDER_L1)

ROW_BOT  = 160                  ; the depth row at the bottom of the window
SCUT     = 22                   ; no stripes above this depth row
NREG     = 16                   ; regions at most
STVSTEP  = 2                    ; the steering's sideways speed builds by this a frame
MAXSPD   = 28 * 256             ; speed (km/h / 10), 8.8; the road goes by
                                ; 2.25 units a frame for each (x25)
ZNEAR    = 380                  ; closer than this: passed
ZFAR     = 8192                 ; further: too small to draw
ZSPAWN   = 9000                 ; roadside objects appear this far ahead
ZHIT     = 900                  ; closer than this: can collide
LANE     = 170                  ; lanes at -170, 0, 170 (the asphalt ends at 256)
HORIZON  = 200                  ; the sky picture's horizon row
MAXLOAD  = 4                    ; pattern copies a step
MAXCAR   = 4                    ; a race's cars at most
.ifdef RACER_LAPS
RACE_LAPS = RACER_LAPS
.else
RACE_LAPS = 2
.endif

ST_DEMO  = 0
ST_PLAY  = 1
ST_OVER  = 2

; --- zero page ----------------------------------------------------------------
ptr     = $02
pp      = $04
t0      = $06
t1      = $07
t2      = $08
t3      = $09
rl      = $0A                   ; compute: depth row, 8.8
rh      = $0B
sxl     = $0D                   ; compute: scroll X
sxh     = $0E
rbn     = $11                   ; compute: the next boundary
ri      = $12                   ; compute: the next region
posf    = $13                   ; the car's place on the track, 24.8
pos0    = $14
pos1    = $15
pos2    = $16
dt      = $17                   ; frames this step
spdl    = $18                   ; speed, units a frame, 8.8
spdh    = $19
platl   = $1A                   ; the car's place across the road: 256 = the
plath   = $1B                   ; asphalt's right edge
joy     = $1C
tdst    = $1D                   ; 2: a glyph's destination
gp      = $1F                   ; 2
ob      = $21                   ; the object
mA      = $22                   ; 2: multiply, signed
mB      = $24                   ; 2: unsigned
mR      = $26                   ; 4
zb      = $2A                   ; 2
sv      = $2C
irq_sa  = $2D
irq_sx  = $2E
irq_sy  = $2F
mptr    = $30                   ; 2: (IRQ) the music frame's XRAM address
stron   = $32
rbreal  = $33
linf    = $46                   ; compute: lin, 16.8
linl    = $47
linh    = $48
pl      = $49                   ; compute: B, 8.8
ph      = $4A
clev    = $4B                   ; compute: the level now
dlev    = $4C
pvl     = $4D                   ; compute: the last entry's scroll X
pvh     = $4E
lp      = $4F                   ; 2: compute: the last entry
hn      = $52                   ; 2: regions: the camera's height over the plane
wb      = $54                   ; the block, its grade and its curve's level
wg      = $55
wlv     = $56
zl4     = $57                   ; zb's low byte / 16 and / 64
zl6     = $58
kcl     = $59                   ; the plane's depth step
kch     = $5A
btv     = $5D                   ; compute: plat15 + B (2)
crg     = $5F                   ; compute: the region a crest row was set for
prh     = $60                   ; compute: the last limited entry's row
pasthid = $61                   ; compute: a hidden region passed
rblo    = $5B                   ; compute: the region's end, 8.8
rbhi    = $5C
stan    = $5D                   ; compute: moving stripes down to this row (0: past)
nlo     = $34                   ; binary search
nhi     = $35
rr      = $36                   ; an object's depth row
kk      = $37
seed    = $38
hp      = $3B                   ; hud: the place
bx_exl  = $3C                   ; 2: the buffer just written
bx_exh  = $3E                   ; 2
bx_eyl  = $40                   ; 2
spt     = $42                   ; 2: the sprite table being built
nextl   = $44                   ; (IRQ) the next entry's line
eidx    = $45                   ; (IRQ) the next entry

; A call in the main loop; with -D RACER_PROF=n, call n is timed.
.macro PCALL routine, n
  .ifdef RACER_PROF
    .if RACER_PROF = n
        jsr prof_start
        jsr routine
        jsr prof_end
    .else
        jsr routine
    .endif
  .else
        jsr routine
  .endif
.endmacro

.code
main:
        lda #<__MPCODE_LOAD__           ; the multiplayer code to $8A00
        sta ptr
        lda #>__MPCODE_LOAD__
        sta ptr + 1
        lda #<__MPCODE_RUN__
        sta spt
        lda #>__MPCODE_RUN__
        sta spt + 1
        ldx #>(__MPCODE_SIZE__ + 255)
        ldy #0
:       lda (ptr),y
        sta (spt),y
        iny
        bne :-
        inc ptr + 1
        inc spt + 1
        dex
        bne :-
        lda #<__WXCODE_LOAD__           ; the weather's code to $B200 (before
        sta ptr                         ; the loader's buffer takes its place
        lda #>__WXCODE_LOAD__           ; in RAM)
        sta ptr + 1
        lda #<__WXCODE_RUN__
        sta spt
        lda #>__WXCODE_RUN__
        sta spt + 1
        ldx #>(__WXCODE_SIZE__ + 255)
        ldy #0
:       lda (ptr),y
        sta (spt),y
        iny
        bne :-
        inc ptr + 1
        inc spt + 1
        dex
        bne :-
        lda #<__BSS_RUN__               ; the variables start at 0
        sta ptr
        lda #>__BSS_RUN__
        sta ptr + 1
        ldx #>(__BSS_SIZE__ + 255)
        lda #0
        tay
:       sta (ptr),y
        iny
        bne :-
        inc ptr + 1
        dex
        bne :-
        ; the character ROM's first 64 characters, while it can be seen
        lda #$33
        sta $01
        ldx #0
:       lda $D000,x
        sta CHARS,x
        lda $D100,x
        sta CHARS + $100,x
        inx
        bne :-
        lda #$35                        ; RAM everywhere but I/O
        sta $01
        lda #<nmi
        sta $FFFA
        lda #>nmi
        sta $FFFB
        lda #0
        sta $D020
        sta $D021
        sta $D015                       ; no VIC-II sprites
        sta $DC02                       ; CIA 1 ports inputs (the joysticks)
        sta $DC03
        sta $3FFF                       ; the VIC-II's idle byte: background
        ldx #24
:       sta $D400,x
        dex
        bpl :-
        lda #$0F
        sta $D418

        lda VICX_CAP_SPR                ; enough sprite entries? (0: 256)
        beq :+
        cmp #S_DROP                     ; (the drops: any over these)
        bcs :+
        ldx #<msg_nospr
        ldy #>msg_nospr
        jmp demo_fail
:
        ; v2: no badlines (X8), the maths unit (X6)
        lda #0
        sta has_math
        sta ctrl_x8
.ifndef RACER_V1
        lda VICX_CAP_FEAT
        bpl @v1
        lda VICX_CAP_FEAT2
        and #VICX_FEAT2_NOBADL
        beq :+
        lda #VICX_CTRL_NOBADL
        sta ctrl_x8
:       lda VICX_CAP_FEAT2
        and #VICX_FEAT2_MATH
        sta has_math
@v1:
.endif
        lda ctrl_x8                     ; without X8: badlines kept away
        bne :+
        lda #1
        sta fld
:       ldx #0                          ; the text screen: spaces (without X8
        lda #$20                        ; the VIC-II's text is in front)
:       sta $0400,x
        sta $0500,x
        sta $0600,x
        sta $06E8,x
        inx
        bne :-
        ; the whole visible frame (as the shooter): PAL 35 lines above the
        ; 200 and 37 below, NTSC 12 and 11
        ldx #35
        ldy #37
        lda #<272
        sta scr_h
        lda #>272
        sta scr_h + 1
        lda #51 - 35
        sta rtop
        lda #50
        sta fps_sec
        lda #1
        sta late
        lda $02A6
        bne :+
        ldx #12
        ldy #11
        lda #223
        sta scr_h
        lda #0
        sta scr_h + 1
        lda #51 - 12
        sta rtop
        lda #60
        sta fps_sec
        lda #0
        sta late
:       VICX_P0_SET VICX_WIDE_LEFT, VICX_STEP_1
        lda #32
        sta VICX_P0_DATA
        sta VICX_P0_DATA
        stx VICX_P0_DATA
        sty VICX_P0_DATA
        VICX_P0_SET VICX_ORDER, VICX_STEP_0
        lda #ORDER
        sta VICX_P0_DATA

        ; the big tables (tables.inc) into RAM; artwork: XRAM -> VRAM, and
        ; the first stage's colours
        XRAM_TO_C64 RAM_TABLES, RACER_RAM, RAM_TABLES_LEN
        DMA_WAIT
        XRAM_TO_C64 CURVES, CURVE_RAM, CURVES_LEN
        DMA_WAIT
        XRAM_TO_VRAM ROAD_TILES, ROAD_TILES_V, ROAD_TILES_LEN
        XRAM_TO_VRAM ROAD_MAP, ROAD_MAP_V, ROAD_MAP_LEN
        XRAM_TO_VRAM SKY_TILES, SKY_TILES_V, SKY_TILES_LEN
        XRAM_TO_VRAM SKY_MAP, SKY_MAP_V, SKY_MAP_LEN
        XRAM_TO_VRAM CAR, CAR_V, CAR_LEN
        XRAM_TO_VRAM PAL, VICX_PALETTE + 16 * 4, 960
        SET_PAL HUD_BG, 12, 14, 36
        SET_PAL HUD_FG, 255, 255, 255
        LAYER_SET VICX_LAYER1, VICX_LMODE_TILE4, VICX_MAP_W256 | VICX_MAP_H32, ROAD_MAP_V, ROAD_TILES_V, 320, 0, 0, 0
        LAYER_SET VICX_LAYER0, VICX_LMODE_TILE8, VICX_MAP_W64 | VICX_MAP_H32, SKY_MAP_V, SKY_TILES_V, 0, 0, 0, 0

        ; the font: glyph 0 a solid blank, then screen codes 1-63, the
        ; space a gap
        VICX_P0_SET FONT_V, VICX_STEP_1
        lda #HUD_BG
        P0_FILL 64
        lda #1
        sta t2
:       jsr glyph
        inc t2
        lda t2
        cmp #64
        bne :-
        ; text patterns: clear
        DMA_DESC 0, VICX_DMA_FILL, VICX_DMA_DST_VRAM, 0, HUD_V, NTEXT * 512, 0, 0, 0, 0, 0, VICX_DMA_NONE
        lda #0
        sta VICX_DMA_CMD
        DMA_WAIT

        ; tables in RAM
        ldx #0
:       txa
        and #$40
        lsr
        lsr
        lsr
        lsr
        sta STR,x
        lda #0
        sta STR0,x
        sta HUDTXT,x
        lda #$20
        sta HUDSHN,x                    ; (shown: spaces, as cleared)
        inx
        bne :-
        ldx #NTEXT * 8 - 1
        lda #$20
:       sta HUDTXT,x
        dex
        bpl :-
.ifdef RACER_EH
        lda #RACER_EH                   ; (test: a fixed entry height)
.elseif .defined(RACER_PROF)
        lda #3                          ; (as at 1 MHz)
.else
        lda #2
.endif
        sta eh
        jsr set_yk

        ; the sprite table
        DMA_DESC 0, VICX_DMA_FILL, VICX_DMA_DST_VRAM, 0, VICX_SPRITES, 1024, 0, 0, 0, 0, 0, VICX_DMA_NONE
        lda #0
        sta VICX_DMA_CMD
        DMA_WAIT
        ldx #0
        txa
:       sta SPRTAB0,x
        sta SPRTAB1,x
        inx
        bne :-
        ldx #NTEXT * 8 - 1              ; the text sprites
:       lda txt_spr,x
        sta SPRTAB0,x
        sta SPRTAB1,x
        dex
        bpl :-
        jsr menu_init                   ; the panel's entries (off), the music's volume
        jsr wx_init                     ; the drops: how many the chip takes
        lda #VICX_S_8BIT | VICX_S_DOUBLE        ; the message: double width
        sta SPRTAB0 + S_MSG * 8 + VICX_S_ATTR
        sta SPRTAB0 + (S_MSG + 1) * 8 + VICX_S_ATTR
        sta SPRTAB1 + S_MSG * 8 + VICX_S_ATTR
        sta SPRTAB1 + (S_MSG + 1) * 8 + VICX_S_ATTR
        ; descriptors: 1 the table (RAM -> $20400), 2 a glyph (8x8 into a
        ; 64-wide pattern), 3 an object's pattern (XRAM -> VRAM)
        DMA_DESC 1, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM, SPRTAB0, VICX_SPRITES, S_DROP * 8, 0, 0, 0, 0, 0, VICX_DMA_NONE
        DMA_DESC 2, VICX_DMA_COPY, VICX_DMA_SRC_VRAM | VICX_DMA_DST_VRAM | VICX_DMA_2D, FONT_V, HUD_V, 8, 8, 8, 64, 0, 0, VICX_DMA_NONE
        DMA_DESC 3, VICX_DMA_COPY, VICX_DMA_SRC_XRAM | VICX_DMA_DST_VRAM, OBJ, OBJ_V, 32, 0, 0, 0, 0, 0, VICX_DMA_NONE

        lda #VICX_CTRL_L0 | VICX_CTRL_SPR | VICX_CTRL_BGTRANS
        ora ctrl_x8
        sta ctrl_sky
        ora #VICX_CTRL_L1
        sta ctrl_road
        lda ctrl_sky
        sta VICX_CTRL
        lda #$5A
        sta seed
        lda #0
        sta fade_t
        sta ready
        sta stage
        sta e_steps
        jsr new_demo
.ifdef RACER_PLAY
  .ifdef RACER_MP
        lda #RACER_MP                   ; (test: a race of n, bots in the rest)
        ldx #0
        jsr mp_new
  .else
        jsr new_game
  .endif
.endif
        jsr first_step
.ifndef RACER_SLOW
        jsr turbo_on                    ; (test RACER_SLOW: 1 MHz)
.endif
        jsr irq_on

; --- the main loop: one step --------------------------------------------------

loop:
:       lda ready                       ; the last step not shown yet
        bne :-
        jsr pkey                        ; P: pause until P again (the IRQs
        bcc p_run                       ; go on showing the last step)
p_hold: lda fcount                      ; (a look a frame)
:       cmp fcount
        beq :-
        jsr pkey
        bcc p_hold
        lda fcount                      ; (the pause is not a slow step)
        sta lastf
p_run:
.ifdef RACER_TURBO
        lda tstep                       ; (test: stop at step n)
        cmp #<RACER_TURBO
        bne :+
        lda tstep + 1
        cmp #>RACER_TURBO
        bne :+
t_frz:  jmp t_frz
:       inc tstep
        bne :+
        inc tstep + 1
:
.endif
        lda #1                          ; a step a frame at most with one-line
        ldx eh                          ; entries, else one every two frames
        cpx #2
        bcc :+
        lda #2
:       sta minf
:       lda fcount                      ; (frames, counted by IRQ A)
        sec
        sbc lastf
        cmp minf
        bcc :-
        ldx fcount
        stx lastf
        cmp #7                          ; (6 frames at most: the ticks catch
        bcc :+                          ; up after a slow step, not forever)
        lda #6
:       sta dt
        jsr net_step                    ; (the network, at the step's start)
.ifdef RACER_STEP
        jsr step_start
.endif
        jsr set_spt
        PCALL sticks, 2
        PCALL state_run, 3
        jsr q_run                       ; (RUN/STOP: quit?  Frozen while it asks)
        bcs q_frz
        jsr ticks                       ; (fixed ticks of 1/50 s, from the frames)
        beq q_frz
:       txa
        pha
        jsr tick_one                    ; (physics; a race: every car's)
        pla
        tax
        dex
        bne :-
q_frz:  PCALL track, 4
        PCALL regions, 5
        PCALL compute, 6
        PCALL objects, 7
        PCALL car_sprite, 8
        PCALL hud, 9
        PCALL fade, 10
.ifdef RACER_STEP
        jsr step_end
.endif
        PCALL handover, 11
        jsr cpu_end
.if .not (.defined(RACER_PROF) .or .defined(RACER_EH))  ; (PROF: IRQs held off, the frames miscounted)
        jsr adapt
.endif
        jmp loop

; The road's detail follows the CPU: an entry is two raster lines to start
; with; three as soon as a step overruns (at 1 MHz: 25 steps a second
; then), and a line less after 16 steps in a row that ended within the
; frame they started in (a light stretch of road, or a fast CPU: the
; Ultimate's turbo, where one-line entries come at 50 steps a second).
.if .defined(RACER_TURBO) .or .defined(RACER_SPIN)      ; (test builds: CODE is full;
.pushseg                                ; MPCODE is copied to $8A00 at the
.segment "MPCODE"                       ; start, before the main loop)
.endif
adapt:  lda fcount                      ; frames this step took
        sec
        sbc lastf
        bne @slow
        inc e_steps
        lda e_steps
        cmp #16
        bcc @rts
        ldx eh
        dex
        bne @set
        beq @rts
@slow:  ldx #0
        stx e_steps
        cmp minf
        bcc @rts                        ; within its frames
        ldx eh
        cpx #3
        beq @rts
        inx
@set:   stx eh
        jsr set_yk
        lda #0
        sta e_steps
@rts:   rts
.if .defined(RACER_TURBO) .or .defined(RACER_SPIN)
.popseg
.endif

; YK: entry k's first window line (low byte), H - eh * (k + 1); and how
; many entries fit (the road may reach up to line 16).
set_yk: lda scr_h
        sta t0
        lda scr_h + 1
        sta t1
        ldx #0
@l:     sec
        lda t0
        sbc eh
        sta t0
        lda t1
        sbc #0
        sta t1
        bne @st                         ; 256 or more
        lda t0
        cmp #40                         ; (the road no higher than line 40)
        bcc @end
@st:    lda t0
        sta YK,x
        inx
        bne @l
        dex
@end:   stx nemax
        rts

; The step's results, for the interrupts: the buffer, the entries, the
; lines, the sky's scroll.  The last road IRQ sends the step's sprite table
; (ready 1 -> 2), and IRQ A at the start of the next frame takes the rest
; (ready 2 -> 0), so the road and the sprites change in the same frame.
handover:
        lda bufw
        sta p_buf
        lda eh
        sta p_eh
        ldx nent
        stx p_n
        lda YK - 1,x                    ; the top entry's first line
        sta t0
        clc
        adc rtop
        sec
        sbc #1
        sta p_line                      ; written during the line before it
        lda skyv                        ; the sky's horizon (regions)
        sta p_skyy
        lda skyv + 1
        and #$0F
        sta p_skyy + 1
        lda skyx + 1
        sta p_skyx
        lda skyx + 2
        and #$0F
        sta p_skyx + 1
        ldy nent                        ; the top entry's scroll, for IRQ A
        dey
        lda (bx_exl),y
        sta p_top
        lda (bx_exh),y
        sta p_top + 1
        lda (bx_eyl),y
        sta p_top + 2
        lda bufw
        eor #1
        sta bufw
        lda #1
        sta ready
        rts

; spt: the sprite table of buffer bufw.
set_spt:
        ldx bufw
        lda buf_spr,x
        sta spt + 1
        lda #0
        sta spt
        rts

; Before the IRQs start: one step's worth, taken at once.
first_step:
        lda #1
        sta dt
        jsr set_spt
        jsr track
        jsr regions
        jsr compute
        jsr car_sprite
        jsr handover
        jsr take
        lda p_buf                       ; and its sprite table
        tax
        lda buf_spr,x
        sta t0
        VICX_P0_SET VICX_DMADESC + 1 * 32 + VICX_D_SRC + 1, VICX_STEP_1
        lda t0
        sta VICX_P0_DATA
        lda #1
        sta VICX_DMA_CMD
        DMA_WAIT
        lda #0
        sta ready
        rts

.ifdef RACER_STEP
.pushseg
.segment "MPCODE"                       ; (test builds: CODE is full; this is
                                        ; copied to $8A00 at the start)
; Test build: steps 64-4095 (most of a lap): the most cycles a step took,
; interrupts and all (CIA 2's timer A), / 256 as VICE's exit code (two PAL
; frames: 153); with RACER_STEP=2, the steps that took three frames or more.
step_start:
        lda #$FF
        sta $DD04
        sta $DD05
        lda #%00010001
        sta $DD0E
        rts
step_end:
        lda #0
        sta $DD0E
        lda #$FF
        sec
        sbc $DD05
        ldx prof_n + 1                  ; (from step 64)
        bne :+
        ldx prof_n
        cpx #64
        bcc @cnt
:       cmp prof_s
        bcc :+
        sta prof_s
:       lda dt                          ; steps of three frames or more
        cmp #3
        bcc @cnt
        inc prof_s + 1
        bne @cnt
  .if RACER_STEP = 3
        inc prof_s + 2
  .else
        dec prof_s + 1
  .endif
@cnt:   inc prof_n
        bne :+
        inc prof_n + 1
:       lda prof_n + 1
        cmp #>4096
        bne @no
  .if RACER_STEP = 3
        lda prof_s + 1
        lsr prof_s + 2
        ror
        lsr prof_s + 2
        ror
        lsr prof_s + 2
        ror
        lsr prof_s + 2
        ror
  .elseif RACER_STEP = 2
        lda prof_s + 1
  .else
        lda prof_s
  .endif
        sta $D7FF
@no:    rts
.popseg
.endif
.ifdef RACER_PROF
.pushseg
.segment "MPCODE"                       ; (test builds: CODE is full; this is
                                        ; copied to $8A00 at the start)
; Test build: the cycles call RACER_PROF of the main loop takes (with
; interrupts off, counted by CIA 2's timer A), averaged over 64 steps after
; the first 64; VICE's exit code is the average / 128.
.pushseg
.segment "WXCODE"                       ; (MPCODE is full in these builds)
prof_start:
        sei
        lda #$FF
        sta $DD04
        sta $DD05
        lda #%00010001                  ; load, run continuously
        sta $DD0E
        rts
.popseg
prof_end:
        lda #0
        sta $DD0E                       ; stop
        cli
.ifdef RACER_PMAX
        lda #$FF                        ; the most of steps 64-4095, / 256
        sec
        sbc $DD05
        ldx prof_n + 1
        bne :+
        ldx prof_n
        cpx #64
        bcc @cnt
:       cmp prof_s
        bcc @cnt
        sta prof_s
@cnt:   inc prof_n
        bne :+
        inc prof_n + 1
:       lda prof_n + 1
        cmp #>4096
        bne :+
        lda prof_s
        sta $D7FF
:       rts
.else
        lda prof_n
        cmp #128
        beq @skip                       ; (done)
        inc prof_n
        lda prof_n
        cmp #65                         ; samples 65-128
        bcc @skip
        sec
        lda #$FF
        sbc $DD04
        sta prof_t
        lda #$FF
        sbc $DD05
        sta prof_t + 1
        clc
        lda prof_s
        adc prof_t
        sta prof_s
        lda prof_s + 1
        adc prof_t + 1
        sta prof_s + 1
        bcc :+
        inc prof_s + 2
:       lda prof_n
        cmp #128
        bcc @skip
        asl prof_s + 1                  ; sum / 8192 = average / 128
        lda prof_s + 2
        rol
        asl prof_s + 1
        rol
        asl prof_s + 1
        rol
        sta $D7FF
@skip:  rts
.endif
.popseg
.endif


; --- turbo ----------------------------------------------------------------------
; The Ultimate's turbo registers, when the user's Turbo Control setting has them
; on (U64 / C64 Ultimate; elsewhere, like the VIC-II's other unused registers,
; they read $FF).  "U64 Turbo Registers": $D031, bits 3-0 the speed (15 the
; fastest); a speed the menu already set is kept.  "TurboEnable Bit": $D030
; bit 0 = 1, the menu's speed.  After loading (the disk wants 1 MHz) and with
; no XRAM window used from here on (those fail in turbo).  The road adapts to
; the speed it gets by itself.  Uses A.

turbo_on:
        lda $D031
        cmp #$FF
        beq @d030
        and #$0F
        bne :+                          ; a speed set already
        lda $D031
        ora #$0F
        sta $D031
:       lda $D031
        sta tspeed
        lda #1
        bne @set
@d030:  lda $D030
        cmp #$FF
        beq @done
        lda #1
        sta $D030
        lda #2
@set:   sta tmode                       ; 1: $D031, 2: $D030 (the menu's TURBO)
        lda #1
        sta turbo
@done:  rts


; --- interrupts -------------------------------------------------------------------

irq_on:
        sei
        lda #<irq_a
        sta $FFFE
        lda #>irq_a
        sta $FFFF
        lda #<300                       ; PAL: IRQ A in the border below the
        ldx #$9B                        ; window, line 300
        ldy late
        bne :+
        lda rtop                        ; NTSC (none below): above the window
        sec
        sbc #6
        ldx #$1B
:       sta ra_line
        stx ra_d011
        sta $D012
        stx $D011
        lda #$01
        sta $D019
        sta $D01A
        lda #0
        sta mf
        sta mf + 1
        cli
        rts

nmi:    rti

; A step's entries for the road IRQs (from IRQ A, or at the start).
take:   ldx p_buf
        lda buf_exl,x
        sta ie_exl + 2
        lda buf_exh,x
        sta ie_exh + 2
        lda buf_eyl,x
        sta ie_eyl + 2
        lda p_n
        sta a_n
        lda p_eh
.ifdef RACER_TURBO
        lda #3                          ; (test: every third entry)
.endif
        sta a_eh
        lda p_line
        sta a_line
        ldx #2
:       lda p_top,x
        sta a_top,x
        dex
        bpl :-
        ldx #3
:       lda p_skyx,x
        sta a_skyx,x
        dex
        bpl :-
        rts

; IRQ A, six lines above the window: layer 1 off (the road starts lower),
; the step waiting if its sprite table went out, the sky's scroll, a frame
; of music; then the road's first IRQ.
irq_a:
        sta irq_sa
        stx irq_sx
        sty irq_sy
        lda #$01
        sta $D019
        lda ctrl_sky
        sta VICX_CTRL
        lda #$1B                        ; (the road's first line is below 256)
        ldx fld                         ; without X8: no badline on the line
        beq :+                          ; before the road
        lda a_line
        clc
        adc #1
        and #7
        ora #$18
:       sta $D011
        lda late                        ; PAL: the step's sprite table now;
        beq :+                          ; it is latched at line 0
        jsr send
:       lda ready
        cmp #2
        bne @same
        jsr take
        lda #0
        sta ready
@same:  lda #<(VICX_LAYER0 + VICX_L_SCROLLX)
        sta VICX_P1_ADDRL
        lda #>(VICX_LAYER0 + VICX_L_SCROLLX)
        sta VICX_P1_ADDRM
        lda #^(VICX_LAYER0 + VICX_L_SCROLLX) | VICX_STEP_1
        sta VICX_P1_ADDRH
        ldx #0
:       lda a_skyx,x
        sta VICX_P1_DATA
        inx
        cpx #4
        bne :-
        lda #<(VICX_LAYER1 + VICX_L_SCROLLX)    ; layer 1 (off up here): the
        sta VICX_P1_ADDRL               ; road's top entry already, in case
        lda a_top                       ; its IRQ is late
        sta VICX_P1_DATA
        lda a_top + 1
        sta VICX_P1_DATA
        lda a_top + 2
        sta VICX_P1_DATA
        jsr music
        inc fcount
.ifdef RACER_TURBO
        ldx tph                         ; (test: this frame's third)
        inx
        cpx #3
        bcc :+
        ldx #0
:       stx tph
        txa
        clc
        adc a_line
.else
        lda a_line
.endif
        sta $D012
        lda #<irq_first
        sta $FFFE
        lda #>irq_first
        sta $FFFF
        lda irq_sa
        ldx irq_sx
        ldy irq_sy
        rti

; The road: an IRQ for each entry, on the line before it, writes scroll X
; (2 bytes) and Y (the low byte) of layer 1 through port 1, and asks for
; the next entry's line.  The first also turns layer 1 on.  About 90
; cycles of each entry's 126 (63 a line); the main program runs in the
; rest.
irq_first:
        sta irq_sa
        stx irq_sx
        lda #1                          ; (the road's lines: net_poll waits)
        sta inroad
        lda ctrl_road
        sta VICX_CTRL
        lda #>(VICX_LAYER1 + VICX_L_SCROLLX)
        sta VICX_P1_ADDRM
        lda #^(VICX_LAYER1 + VICX_L_SCROLLX) | VICX_STEP_1
        sta VICX_P1_ADDRH
        lda #<irq_e
        sta $FFFE
        lda #>irq_e
        sta $FFFF
        lda a_line
.ifdef RACER_TURBO
        clc
        adc tph
.endif
        sta nextl
        lda #0
        sta d11hi
        ldx a_n
        dex
.ifdef RACER_TURBO
        txa
        sec
        sbc tph
        tax
.endif
        jmp ie_put
irq_e:  sta irq_sa
        stx irq_sx
        ldx eidx
ie_put: lda #<(VICX_LAYER1 + VICX_L_SCROLLX)
        sta VICX_P1_ADDRL
ie_exl = *
        lda EXL0,x
        sta VICX_P1_DATA
ie_exh = *
        lda EXH0,x
        sta VICX_P1_DATA
ie_eyl = *
        lda EYL0,x
        sta VICX_P1_DATA
        lda #$01
        sta $D019
        dex                             ; (one-line entries: up to 232, so
        cpx #$FF                        ; not BMI)
        beq ie_last
.ifdef RACER_TURBO
        dex
        cpx #$FF
        beq ie_last
        dex
        cpx #$FF
        beq ie_last
.endif
        stx eidx
        lda nextl                       ; the next entry's line
        clc
        adc a_eh
        sta nextl
        sta $D012
        bcc :+
        lda #$80                        ; (past line 255)
        sta d11hi
        lda #$9B
        sta $D011
:       lda fld
        bne ie_fld
        lda irq_sa
        ldx irq_sx
        rti
ie_chk: lda nextl                       ; (without X8) already there: that
        sec                             ; entry now, or its IRQ would never
        sbc $D012                       ; come
        beq :+
        bmi :+
        lda irq_sa
        ldx irq_sx
        rti
:       ldx eidx
        jmp ie_put
; Without X8 (no badlines), the VIC-II's Y scroll is set so that none of
; the lines up to the next entry's is a badline, which would hold the CPU
; for 40 cycles and make an entry's writes late (the VIC-II shows nothing
; but spaces and its idle byte anyway).
ie_fld: lda nextl
        clc
        adc #1
        and #7
        ora #$18
        ora d11hi
        sta $D011
        jmp ie_chk
; After the last entry: a step waiting sends its sprite table (it is
; latched at the start of the next frame, where IRQ A takes the rest);
; then IRQ A.
ie_last:
        lda #0
        sta inroad
        lda late                        ; NTSC: the table now, for line 0
        bne :+
        jsr send
:       lda ra_d011
        sta $D011
        lda ra_line
        sta $D012
        lda #<irq_a
        sta $FFFE
        lda #>irq_a
        sta $FFFF
        lda irq_sa
        ldx irq_sx
        rti

; (IRQ) A step waiting sends its sprite table, through port 1 and DMA
; descriptor 1; IRQ A takes the rest of it.  Uses A, X.
send:   lda ready
        cmp #1
        bne @no
        lda VICX_DMA_CMD
        bmi @no                         ; busy: next frame
        lda #VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM       ; (descriptor 1 is
        jsr d1_set                                      ; the music's too)
        lda #0
        sta VICX_P1_DATA
        ldx p_buf
        lda buf_spr,x
        sta VICX_P1_DATA
        lda #0
        sta VICX_P1_DATA
        sta VICX_P1_DATA
        lda #<VICX_SPRITES
        sta VICX_P1_DATA
        lda #>VICX_SPRITES
        sta VICX_P1_DATA
        lda #^VICX_SPRITES
        sta VICX_P1_DATA
        lda #0
        sta VICX_P1_DATA
        lda spr_len                     ; (the entries the chip has, to 96)
        sta VICX_P1_DATA
        lda spr_len + 1
        sta VICX_P1_DATA
        lda #1
        sta VICX_DMA_CMD
        lda spin_req                    ; a spin's frame for this table
        beq :+
        jsr spin_dma
:       lda #2
        sta ready
@no:    rts

; (IRQ) spin_req's 4 KB into P_CARL and P_CARR, by descriptor 1, after the
; sprite table's copy (done: the CPU was held), so both show from the same
; frame on.  It runs on while the CPU goes on.  Uses A, X.
spin_dma:
:       lda VICX_DMA_CMD                ; (an object's copy may be running)
        bmi :-
        lda #VICX_DMA_SRC_XRAM | VICX_DMA_DST_VRAM
        jsr d1_set
        ldx spin_req
        lda #0
        sta VICX_P1_DATA
        lda spin_sm - 1,x
        sta VICX_P1_DATA
        lda spin_sh - 1,x
        sta VICX_P1_DATA
        lda #0
        sta VICX_P1_DATA
        sta VICX_P1_DATA
        lda #>(CAR_V + 2048)
        sta VICX_P1_DATA
        lda #^(CAR_V + 2048)
        sta VICX_P1_DATA
        lda #0
        sta VICX_P1_DATA
        sta VICX_P1_DATA
        lda #>4096
        sta VICX_P1_DATA
        lda #1
        sta VICX_DMA_CMD
        lda #0
        sta spin_req
        rts

;(IRQ) Port 1 at descriptor 1's flags (+1), stepping, and A there.
d1_set: ldx #<(VICX_DMADESC + 1 * 32 + VICX_D_FLAGS)
        stx VICX_P1_ADDRL
        ldx #>(VICX_DMADESC + 1 * 32 + VICX_D_FLAGS)
        stx VICX_P1_ADDRM
        ldx #^(VICX_DMADESC + 1 * 32 + VICX_D_FLAGS) | VICX_STEP_1
        stx VICX_P1_ADDRH
        sta VICX_P1_DATA
        rts

; One frame of the music (the song msong, rendered by the kit's sidplay.py:
; the SID's 25 registers a frame, stored a register at a time) into the
; SID; it loops.
; The frame comes from XRAM by DMA (descriptor 1) into mbuf: the CPU halts
; while it runs, so it is there at the next instruction.  (Not through an
; XRAM window: those fail in the Ultimate's turbo.)  Only in a game, and
; not with MUSIC NONE: else the voices and the volume off.  Uses A, X, Y.
music:  lda state
        cmp #ST_PLAY
        bne @mute
        lda msong
        cmp #NSONGS
        bcc @wait
@mute:  lda #0
        sta $D404
        sta $D40B
        sta $D412
        sta $D418
        rts
@wait:  lda VICX_DMA_CMD                ; a DMA of the main program's first
        bmi @wait                       ; (a start while busy is ignored)
        lda #VICX_DMA_SRC_XRAM | VICX_DMA_DST_C64 | VICX_DMA_2D
        jsr d1_set
        clc                             ; the song's start + mf: register 0
        lda sbase_l                     ; of frame mf (a song is stored a
        adc mf                          ; register at a time, its n frames
        sta VICX_P1_DATA                ; each: build.py)
        lda sbase_m
        adc mf + 1
        sta VICX_P1_DATA
        lda sbase_h
        adc #0
        sta VICX_P1_DATA
        lda #0
        sta VICX_P1_DATA
        lda #<mbuf                      ; to mbuf
        sta VICX_P1_DATA
        lda #>mbuf
        sta VICX_P1_DATA
        lda #0
        sta VICX_P1_DATA
        sta VICX_P1_DATA
        lda #1                          ; 25 rows of a byte, n apart in XRAM
        sta VICX_P1_DATA                ; (n = spages * 256), 1 apart in mbuf
        lda #0
        sta VICX_P1_DATA
        lda #25
        sta VICX_P1_DATA
        lda #0
        sta VICX_P1_DATA
        sta VICX_P1_DATA
        lda spages
        sta VICX_P1_DATA
        lda #1
        sta VICX_P1_DATA
        lda #0
        sta VICX_P1_DATA
        lda #1
        sta VICX_DMA_CMD
:       lda VICX_DMA_CMD                ; (done already: the CPU was held)
        bmi :-
        ldy #23
:       lda mbuf,y
        sta $D400,y
        dey
        bpl :-
        lda mbuf + 24                   ; the volume, scaled by the menu's
        and #$F0
        sta mtmp
        lda mbuf + 24
        and #$0F
        ora volx16
        tay
        lda vtab,y
        ora mtmp
        sta $D418
        inc mf
        bne :+
        inc mf + 1
        lda mf + 1
        cmp spages
        bne :+
        lda #0
        sta mf + 1
:       rts

; --- the track ------------------------------------------------------------------

; The sky's scroll by the curve (cent_calc's mR), a frame at a time.
track:  jsr cent_calc
        jmp track_sky

; The segment the car is on (si), the push out of the curves (cent; mR:
; curve * the distance a frame).  Each tick (physics), for the car in
; play, and each step (track).
cent_calc:
        lda pos1                        ; the 1 KB block in the lap
        lsr
        lsr
        sta t0
        lda pos2
        and #3
        asl
        asl
        asl
        asl
        asl
        asl
        ora t0
        sta blk
@find:  ldx si
        inx
        cpx #NSEG
        bne :+
        ldx #0                          ; the last segment: on until the lap ends
        lda blk
        ldy si
        cmp seg_blk,y
        bcs @found
        stx si                          ; the lap has wrapped
        jmp @find
:       lda blk
        cmp seg_blk,x
        bcc @found
        stx si
        jmp @find
@found:
        ; the push out of the curve: (curve * speed) / 128, a frame
        ldy si
        lda seg_c,y
        sta mA
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx mA + 1
        lda spdh                        ; the distance a frame: 2.25 speed
        lsr                             ; (2 speed + speed / 4: 9 speed
        lsr                             ; would not fit a byte with nitro)
        sta mB
        lda spdh
        asl
        adc mB
        sta mB
        lda #0
        sta mB + 1
        jsr mul16
        lda mR                          ; / 64
        sta t0
        lda mR + 1
        ldx #7
:       cmp #$80
        ror
        ror t0
        dex
        bne :-
        sta cent + 1
        lda t0
        sta cent
        rts
track_sky:
        ; the sky: scroll X += curve * speed / 8 a frame (8.8, 16.8 total)
        ldx dt
:       lda mR
        sta t0
        lda mR + 1
        sta t1
        ldy #3
:       lda t1
        cmp #$80
        ror t1
        ror t0
        dey
        bne :-
        clc
        lda skyx
        adc t0
        sta skyx
        lda skyx + 1
        adc t1
        sta skyx + 1
        lda t1
        and #$80
        beq :+
        lda #$FF
:       adc skyx + 2
        sta skyx + 2
        dex
        bne :---
        rts                             ; (the stage: tick_x)

; The regions in view, from the car out: stretches of road of one grade and
; one curve.  For each, where it ends (a depth row, 8.8: RBH and RBL, 0 for
; the last), its depth step an entry (RK) and its curve's level (RL, -4 to
; 4).
;
; The hills: the lap is 256 blocks of 1024 units, each a plane with its own
; grade (blk_g, build.py's racer_grades: rounded off, so a hill is a row
; of bends).  Seen from the camera, a plane's depth rows go
; by evenly down the screen, 256 / H rows a line, H the camera's height
; over that plane where the camera is (256: its height over the road it
; stands on), and at a bend d in the grade z units ahead H changes by
; d * z / 256.  So a rise ahead takes more lines and stands up over the
; horizon, a drop takes fewer, and where H comes to nothing the road beyond
; is behind the crest (hidden: occl).  The sky's horizon is
; where a level road would end: the first plane's vanishing line, lower by
; its grade.
;
; With one-line entries (turbo) every block is a plane, out to depth row 3;
; with two and three lines the planes are two blocks long (blk_g2; four
; from 8192 units on, blk_g4) and end at depth row 4: about 300 cycles a plane here, and as many in compute.
regions:
        ; plat15 = plat * 1.5
        lda plath
        cmp #$80
        lda plath
        ror
        sta t1
        lda platl
        ror
        clc
        adc platl
        sta plat15
        lda t1
        adc plath
        sta plat15 + 1
        ldx #>blk_run                   ; the tables for the entry's height
        ldy #$55                        ; (21760 units: depth row 3)
        lda eh
        cmp #2
        lda #>blk_g
        bcc :+
        lda #>blk_g2
        ldx #>blk_run2
        ldy #$40
:       sta @g0 + 2
        sta @g1 + 2
        stx @r0 + 2
        sty @zend + 1
        ldy blk                         ; from the car's block
        sty wb
@g0:    lda blk_g,y
        sta wg
        lda blk_lv,y
        sta wlv
        sec                             ; zb: to the next block's start
        lda #0
        sbc pos0
        sta zb
        lda pos1
        and #3
        sta t0
        lda #4
        sbc t0
        sta zb + 1
        lda zb                          ; (its low byte / 16 and / 64, for
        lsr                             ; the tables of depth rows)
        lsr
        lsr
        lsr
        sta zl4
        lsr
        lsr
        sta zl6
        lda #0                          ; H = 256: a row a line
        sta hn
        sta kcl
        lda #1
        sta hn + 1
        lda eh
        sta kch
        lda #0                          ; nothing hidden yet
        sta debt
        sta debt + 1
        ldx #0                          ; X: the region
@walk:  ldy wb
@r0:    lda blk_run,y                   ; blocks to the next change
        cmp #22
        bcs @jlast
        tay
        clc
        adc wb
        sta wb
        dey                             ; zb += (n - 1) * 1024
        tya
        asl
        asl
        clc
        adc zb + 1
        sta zb + 1
@zend:  cmp #$55                        ; the road's end
        bcc :+
@jlast: jmp @last
:       ; its depth row: 8.8 under 4096 units (rn, rnf), sixteenths beyond
        ; (rq); not in view under 410.  (Whole rows here moved a curve's
        ; start by a row at a time, and the far road with it.)
        cmp #$10
        bcs @far
        cmp #2
        bcs :+
        cmp #1
        bcc @bend
        ldy zb
        cpy #$9A
        bcc @bend
:       asl
        asl
        asl
        asl
        ora zl4
        tay
        lda rn,y
        sta RBH,x
        lda rnf,y
        sta RBL,x
        jmp @reg
@far:   asl
        asl
        ora zl6
        bcs :+
        sbc #63                         ; (carry clear: - 64)
        tay
        lda rq,y
        bcs @spl                        ; (always)
:       tay
        lda rq + 192,y
@spl:   tay
        lsr
        lsr
        lsr
        lsr
        sta RBH,x
        tya
        asl
        asl
        asl
        asl
        sta RBL,x
@reg:   lda debt + 1                    ; the region that ends here: in
        ora debt                        ; sight unless a crest is in the way
        bne @occ
        lda hn + 1
        bmi @occ
        bne :+
        lda hn
        cmp #16
        bcc @occ
:       lda kcl
        sta RKL,x
        lda kch
        sta RKH,x
        lda wlv
        sta RL,x
        bcs @regd                       ; (always)
@occ:   jsr occl
@regd:
        txa
        bne :+
        jsr skyof
:       inx
@bend:  ldy wb                          ; beyond: the curve's level, and H
        lda blk_lv,y                    ; += bend * zb / 256
        sta wlv
@g1:    lda blk_g,y
        tay
        sec
        sbc wg
        sty wg
        bne :+
        jmp @next
:       ldy has_math
        beq @soft
        sta VICX_MATH_BL
        ldy #0
        cmp #$80
        bcc :+
        dey
:       sty VICX_MATH_BH
        lda zb
        sta VICX_MATH_AL
        lda zb + 1
        sta VICX_MATH_AH
        lda #VICX_MATH_MULS
        sta VICX_MATH_OP
:       lda VICX_MATH_OP
        bmi :-
        clc
        lda hn
        adc VICX_MATH_R1
        sta hn
        lda hn + 1
        adc VICX_MATH_R2
        jmp @hst
@soft:  sta mA
        cmp #$80
        bcc :+
        dey                             ; (Y was 0)
:       sty mA + 1
        lda zb
        sta mB
        lda zb + 1
        sta mB + 1
        jsr mul16
        clc
        lda hn
        adc mR + 1
        sta hn
        lda hn + 1
        adc mR + 2
@hst:   sta hn + 1
@k:     jsr kofh
@next:  cpx #NREG - 1
        bcs @last
        lda zb + 1                      ; to the block after it
        clc
        adc #4
        sta zb + 1
        cmp #$20                        ; from 8192 units on, entries of two
        bcc :+                          ; and three lines: planes of four blocks
        ldy eh
        dey
        beq :+
        lda #>blk_g4
        sta @g1 + 2
        lda #>blk_run4
        sta @r0 + 2
:       jmp @walk
@last:  lda #0
        sta RBH,x
        sta RBL,x
        jsr occl
        txa
        bne :+
        jsr skyof
:       rts

; Region X (from the last one's end to depth row RBH.RBL, on the plane hn): its step,
; or hidden (RKH $FF: compute passes its rows without a line).  Behind a
; crest the road first falls away under the line of sight (hn negative):
; debt is how many lines it is below what was last seen (8.8).  A plane
; that rises again pays that off, hn / 256 lines a row, and shows from the
; row where nothing is owed: there the region is split, so the far road
; stands on the crest, as narrow as it is that far away.  Uses A, Y, t2,
; t3, mA, mB, mR; may add a region.
occl:   lda wlv
        sta RL,x
        lda #0                          ; t3.t2 = where it starts: the last
        ldy #ROW_BOT                    ; region's end, or the window's bottom
        cpx #0
        beq :+
        lda RBL - 1,x
        ldy RBH - 1,x
:       sta t2
        sty t3
        sec                             ; mB = its rows / 2
        sbc RBL,x
        sta mB
        tya
        sbc RBH,x
        lsr
        sta mB + 1
        ror mB
        lda hn + 1
        bmi @calc
        bne @over
        lda hn
        cmp #16
        bcc @hide                       ; (seen edge on)
@over:  lda debt
        ora debt + 1
        bne @calc
@show:  lda kcl
        sta RKL,x
        lda kch
        sta RKH,x
        rts
@calc:  lda hn                          ; the lines it rises (or falls, hn
        sta mA                          ; negative): rows * hn / 256
        lda hn + 1
        sta mA + 1
        jsr mul16
        asl mR + 1
        rol mR + 2
        rol mR + 3
        bmi @under
        bne @part
        lda debt
        cmp mR + 1
        lda debt + 1
        sbc mR + 2
        bcc @part
@under: sec                             ; debt -= that: not all paid yet, or
        lda debt                        ; more owed
        sbc mR + 1
        sta debt
        lda debt + 1
        sbc mR + 2
        sta debt + 1
        bpl @hide
        lda #$7F                        ; (127 lines at most)
        sta debt + 1
@hide:  lda #$FF
        sta RKH,x
        txa                             ; one region with the last, if that
        beq :+                          ; is hidden and on the same curve
        lda RKH - 1,x
        cmp #$FF
        bne :+
        lda RL - 1,x
        cmp RL,x
        bne :+
        lda RBL,x
        sta RBL - 1,x
        lda RBH,x
        sta RBH - 1,x
        dex
:       rts
@part:  cpx #NREG - 2                   ; (room for one more?)
        bcs @paid
        ldy eh                          ; (entries of two and three lines:
        dey                             ; all of it hidden)
        beq :+
        lda #0
        sta debt
        sta debt + 1
        jmp @hide
:       lda kcl                         ; the rows hidden: debt * the step
        sta mA
        lda kch
        sta mA + 1
        lda debt
        sta mB
        lda debt + 1
        sta mB + 1
        jsr mul16
        lda RBL,x                       ; the region moves up one, the hidden
        sta RBL + 1,x                   ; part before it
        lda RBH,x
        sta RBH + 1,x
        sec
        lda t2
        sbc mR + 1
        sta RBL,x
        lda t3
        sbc mR + 2
        sta RBH,x
        lda #$FF
        sta RKH,x
        inx
        lda wlv
        sta RL,x
@paid:  lda #0
        sta debt
        sta debt + 1
        jmp @show

; skyv = the sky's scroll Y: its horizon row on the window line where a
; level road would end, scr_h - 160 * H / 256 + grade, for the first plane
; in view (H in hn, its grade in wg).  Uses A, Y, t0, t1.
skyof:  lda hn                          ; 5 H / 8
        sta t0
        lda hn + 1
        sta t1
        asl t0
        rol t1
        asl t0
        rol t1
        clc
        lda t0
        adc hn
        sta t0
        lda t1
        adc hn + 1
        lsr
        ror t0
        lsr
        ror t0
        lsr
        ror t0
        sta t1
        clc                             ; + HORIZON - scr_h
        lda t0
        adc #<HORIZON
        sta t0
        lda t1
        adc #>HORIZON
        sta t1
        sec
        lda t0
        sbc scr_h
        sta t0
        lda t1
        sbc scr_h + 1
        sta t1
        ldy #0                          ; - the grade
        lda wg
        bpl :+
        dey
:       sty skyv + 1
        sec
        lda t0
        sbc wg
        sta skyv
        lda t1
        sbc skyv + 1
        sta skyv + 1
        rts

; kcl, kch = the depth step an entry (8.8) of a plane the camera is hn
; over: eh * 65536 / hn (nothing for hn under 16 or negative: behind a
; crest, occl hides it).  Three-line entries: from ktab3; two:
; ktab, doubled; one: the maths unit's division, or ktab and the next
; value, for hn's two low bits.  Uses A, Y, t0, t1.
kofh:   lda hn + 1
        bmi @jmax
        cmp #4
        bcs @jbig
        ldy eh
        dey
        bne :+
        ldy has_math
        bne @jdiv
:       lsr                             ; Y = hn / 4
        sta t1
        lda hn
        ror
        lsr t1
        ror
        tay
        cpy #4
        bcc @jmax
@tab:   lda eh
        cmp #2
        beq @two
        bcc @one
        lda ktab3_lo,y
        sta kcl
        lda ktab3_hi,y
        sta kch
        rts
@jmax:  rts                             ; (hidden: occl)
@jbig:  jmp @big
@jdiv:  jmp @div
@two:   lda ktab_lo,y
        asl
        sta kcl
        lda ktab_hi,y
        rol
        sta kch
        rts
@one:   lda ktab_hi,y
        sta kch
        sec                             ; less (this - the next) * (hn & 3) / 4
        lda ktab_lo,y
        sta kcl
        sbc ktab_lo + 1,y
        sta t0                          ; (under 256 from hn = 64 on)
        lda ktab_hi,y
        sbc ktab_hi + 1,y
        bne @rts
        lda hn
        and #3
        beq @rts
        sta t1
        lda #0
        lsr t1
        bcc :+
        lsr t0                          ; a quarter
        lsr t0
        lda t0
        asl t0
        asl t0
:       lsr t1
        bcc :+
        lsr t0                          ; a half
        clc
        adc t0
:       sta t0
        sec
        lda kcl
        sbc t0
        sta kcl
        bcs @rts
        dec kch
@rts:   rts
@big:   cmp #$10                        ; 1024 on: by hn / 16, a quarter of it
        bcc :+
        ldy #255
        bne @bq
:       sta t1
        lda hn
        lsr t1
        ror
        lsr t1
        ror
        lsr t1
        ror
        lsr t1
        ror
        tay
@bq:    lda eh
        pha
        cmp #2
        bcs :+
        lda #2                          ; (one line: no rounding off)
        sta eh
:       jsr @tab
        pla
        sta eh
        cmp #2
        bcs :+
        lsr kch                         ; (it was doubled)
        ror kcl
:       lsr kch
        ror kcl
        lsr kch
        ror kcl
        rts
@div:   lda hn
        cmp #16
        lda hn + 1
        sbc #0
        bcs :+
        rts
:       lda #$FF
        sta VICX_MATH_AL
        sta VICX_MATH_AH
        lda hn
        sta VICX_MATH_BL
        lda hn + 1
        sta VICX_MATH_BH
        lda #VICX_MATH_DIVU
        sta VICX_MATH_OP
:       lda VICX_MATH_OP
        bmi :-
        lda VICX_MATH_QUOT
        sta kcl
        lda VICX_MATH_QUOT + 1
        sta kch
        rts

; A = 16 times the depth row of distance zb (4096 to 21845), from rq.  Uses
; Y, t0, t1.
rq16:   lda zb                          ; zb / 64 - 64
        asl
        sta t0
        lda zb + 1
        rol
        sta t1
        asl t0
        rol t1
        bcs :+
        lda t1
        sec
        sbc #64
        tay
        lda rq,y
        rts
:       ldy t1
        lda rq + 192,y
        rts

; --- the road: computing the entries -------------------------------------------

; Entries from the bottom of the window up, into buffer bufw: the depth row
; r goes from 160 down by each region's step until it passes 0 (the
; horizon) or the entries run out.  Scroll X is the road's centre:
;
;   320 (the picture's centre) + the car's place across * 1.5 r / 256
;   + the curves
;
; The curves in perspective: in a region of constant curve the road's
; offset is X(z) = a + b z + c z * z (z the distance), and on the screen
; X / z, so in the depth row r = 65536 / z it is  A / r + B r + C.  A / r
; comes from a table for each of the nine curve levels (cq_*, A = -level
; * 500), B r + C is a running sum (lin, its change an entry dlin); where
; a region ends, lin jumps and its slope changes by what keeps the road
; and its direction continuous at the region's start, to the fraction of a
; row (the unit tables cu and cu2: 500 / r and 500 / r^2; cuf and cu2f in
; eighths of a row near the horizon).  lin is kept at r's whole row, the
; row the entry shows and the one A / r is looked up at.  So a curve far
; ahead already swings the road's far end aside, as it should, and grows
; as it comes, smoothly from frame to frame.  About 140 cycles an entry.
;
; Near the horizon (above SCUT) a curve moves the road sideways faster than
; the road is wide, and three-line entries would stop touching: there an
; entry's centre moves from the last one's by r pixels at most (the road
; is 3 r wide), so the far road stays one piece (@lfar).
compute:
        lda #$2C                        ; (BIT: no limit below SCUT)
        sta @lim
        ldx bufw
        lda #0
        sta bx_exl
        sta bx_exh
        sta bx_eyl
        lda buf_exl,x
        sta bx_exl + 1
        lda buf_exh,x
        sta bx_exh + 1
        lda buf_eyl,x
        sta bx_eyl + 1
        lda buf_exl,x
        sta @exl + 2
        sta @exl2 + 2
        lda buf_exh,x
        sta @exh + 2
        lda buf_eyl,x
        sta @eyl + 2
        lda #>STR
        sta @strp + 2
        lda #$B9                        ; (LDA abs,Y)
        sta @strp
        lda #1
        sta stron
        sta stan
        ; lin at the bottom: 320 + plat * 240 / 256
        lda platl
        sta mA
        lda plath
        sta mA + 1
        lda #240
        sta mB
        lda #0
        sta mB + 1
        jsr mul16
        sec                             ; (and half a pixel: rounded)
        lda mR + 1
        adc #<320
        sta linl
        lda mR + 2
        adc #>320
        sta linh
        lda #0
        sta linf
        sta rl
        sta ri
        sta clev                        ; (level 0 below the first region)
        sta pl
        sta ph
        sta rblo
        sta hid_hi
        sta pasthid
        ldy #<@lfar                     ; the limit's path (@lim), and the
        lda #>@lfar                     ; crest's row (crg: $FF none yet;
        ldx #$80                        ; with two and three lines, $80 a
        stx crg                         ; region that never comes up: off)
        ldx eh
        dex
        bne :+
        dex
        stx crg
        ldy #<@lfar1
        lda #>@lfar1
:       sty @lim + 1
        sta @lim + 2
        ldx #0
        lda #ROW_BOT
        sta rh
        lda #255
        sta rbn
        sta rbreal
        ldx #0
@ent:   lda rh
        cmp rbn
        bcs @go
        jmp @newreg
@go:    tay
        sbc YK,x                        ; scroll Y: row r on the entry's line
@eyl:   sta EYL0,x
        clc                             ; scroll X: lin (half a pixel up:
        lda linl                        ; rounded) + the curve's A / r
@qtl:   adc cq_lo,y
@exl:   sta EXL0,x
        sta sxl
        lda linh
@qth:   adc cq_hi,y
        sta sxh
@lim:   bit @lfar                       ; (JMP above SCUT)
        cmp #3
        bcs @clamp
@lret:  lda zl,y                        ; the stripe: bit 6 of the depth plus
        adc pos0                        ; the car's place
        tay
@strp:  lda STR,y
        ora sxh
@exh:   sta EXH0,x
        sec                             ; r -= the region's step
        lda rl
@kl:    sbc #0
        sta rl
        bcc @bor
        lda rh
@kh:    sbc #0
        sta rh
        bcc @low
        clc                             ; lin += dlin
        lda linf
@dl:    adc #0
        sta linf
        lda linl
@dh:    adc #0
        sta linl
        lda linh
@ds:    adc #0
        sta linh
@nx:    inx
        cpx nemax
        bcc @ent
@end:   stx nent
        rts
@bor:   lda rh                          ; (a whole row more: lin += dlin2)
@kh2:   sbc #0
        sta rh
        bcc @low
        clc
        lda linf
@dl2:   adc #0
        sta linf
        lda linl
@dh2:   adc #0
        sta linl
        lda linh
@ds2:   adc #0
        sta linh
        jmp @nx
@low:   lda rbhi                        ; past the road's end; or a long step
        cmp #3                          ; (a plane seen nearly edge on) went
        bcc @end                        ; past its region: on from that end
        sta rh
        lda rblo
        sta rl
        inx
        cpx nemax
        bcs @end
        ldy ri
        jmp @kset
@clamp: lda sxh                         ; far off the road: left of 0, the
        bpl :+                          ; same copy's right side (its grass,
        and #3                          ; the same shade: X mod 1024; a clamp
        sta sxh                         ; to 0 put the road in sight, bent)
        jmp @sxl
:       cmp #4                          ; 768-1023 as it is; past 1023 (not
        bcc @sxl                        ; met): 1023
        lda #$FF
        sta sxl
        lda #3
        sta sxh
@sxl:   lda sxl
@exl2:  sta EXL0,x
        clc
        jmp @lret
@lfar:  sec                             ; scroll X - the last entry's
        lda sxl                         ; (two- and three-line entries)
        sbc pvl
        sta t0
        lda sxh
        sbc pvh
        bmi @lneg
        bne @lpos
        lda t0
        cmp slim,y
        bcc @lkt
@lpos:  clc                             ; more than r to the right
        lda pvl
        adc slim,y
        sta sxl
        lda pvh
        adc #0
        sta sxh
        jmp @lkt
@lneg:  cmp #$FF
        bne @lng2
        lda t0
        cmp snlim,y
        bcs @lkt
@lng2:  sec                             ; more than r to the left
        lda pvl
        sbc slim,y
        sta sxl
        lda pvh
        sbc #0
        sta sxh
@lkt:   lda sxl
        sta pvl
        lda sxh
        sta pvh
        cmp #3
        bcc :+
        jmp @clamp
:       jmp @sxl
@lfar1: ; One-line entries (turbo, time to spare): scroll X at r itself,
        ; not its whole row, so that a line whose depth slides (the top of
        ; a crest) slides too: + (plat15 + B + L * (cu(r) - cu(r + 1)))
        ; * r's fraction (sixteenths).  And the limit is 2 r a line (they
        ; still touch) up to the first hidden region.
        lda btv + 1
        sta t0
        ldy #0
        cmp #$80
        bcc :+
        dey
:       sty t1
        ldy rh
        lda clev
        beq @fq1
        sta t3
        bpl @fqp
@fqn:   sec
        lda t0
        sbc cud,y
        sta t0
        bcs :+
        dec t1
:       inc t3
        bne @fqn
        beq @fq1
@fqp:   clc
        lda t0
        adc cud,y
        sta t0
        bcc :+
        inc t1
:       dec t3
        bne @fqp
@fq1:   lda rl
        sta t3
        lda #0
        sta mR
        sta mR + 1
        ldy #4
@fqb:   asl mR
        rol mR + 1
        asl t3
        bcc :+
        clc
        lda mR
        adc t0
        sta mR
        lda mR + 1
        adc t1
        sta mR + 1
:       dey
        bne @fqb
        clc
        lda mR
        adc #8
        sta mR
        lda mR + 1
        adc #0
        ldy #4
:       cmp #$80
        ror
        ror mR
        dey
        bne :-
        sta mR + 1
        clc
        lda sxl
        adc mR
        sta sxl
        lda sxh
        adc mR + 1
        sta sxh
        ldy rh
        lda slim,y
        sta t2
        lda pasthid
        bne @l1
        lda prh
        sec
        sbc rh
        bmi :+
        cmp #3
        bcs @l1
:       asl t2
@l1:    lda #0
        sec
        sbc t2
        sta t3
        lda rh
        sta prh
        sec                             ; scroll X - the last entry's
        lda sxl
        sbc pvl
        sta t0
        lda sxh
        sbc pvh
        bmi @l1neg
        bne @l1pos
        lda t0
        cmp t2
        bcc @l1ok
@l1pos: clc
        lda pvl
        adc t2
        sta sxl
        lda pvh
        adc #0
        sta sxh
        jmp @lkt
@l1neg: cmp #$FF
        bne @l1ng2
        lda t0
        cmp t3
        bcs @l1ok
@l1ng2: sec
        lda pvl
        sbc t2
        sta sxl
        lda pvh
        sbc #0
        sta sxh
@l1ok:  jmp @lkt
@lowr:  lda rbhi                        ; (@low from @newreg, the entry
        cmp #3                          ; counted already)
        bcs :+
        dex
        jmp @end
:       sta rh
        lda rblo
        sta rl
        ldy ri
        jmp @kset
; The next row to stop at (rbn): the region's end (rbreal) or, with
; stripes, SCUT.
@newreg:
        lda rh
        cmp #3                          ; (rows 0-2: hardly a road; rbreal
        bcs :+                          ; is 3 at least, so they come here)
        jmp @lowr
:       cmp rbreal                      ; the region's end?
        bcc :+
        jmp @strc
:       ldy rblo                        ; (it ends within a row: past that?)
        beq @rend
        adc #1
        cmp rbreal
        bcc @rend
        lda rl
        cmp rblo
        bcc @rend
        lda rh                          ; not yet (but the stripes end and
        ldy stron                       ; the limit starts here too, or the
        beq :+                          ; far road jumps by the step on the
        cmp #SCUT                       ; frames an entry lands here)
        bcs :+
        jmp @strc
:       sec
        jmp @go
@rend:  ldy ri
        bne :+
        jmp @kset
:       ; A crest: the region ahead is hidden.  The last entry shows the
        ; crest's own row instead of the one it landed on (anywhere up to
        ; a step nearer: the plane is nearly edge on there, and that row
        ; flipped from frame to frame); lin to that whole row.
        lda crg                         ; (one-line entries only)
        cmp #$80
        beq @nocr
        lda RKH,y
        cmp #$FF
        bne @nocr
        cpy crg
        beq @nocr
        txa
        beq @nocr
        sty crg
        dex
        sec
        lda rbhi
        sbc rh
        sta mB
        lda #0
        sta mB + 1
        lda btv
        sta mA
        lda btv + 1
        sta mA + 1
        jsr mul16
        clc
        lda linf
        adc mR
        sta linf
        lda linl
        adc mR + 1
        sta linl
        lda linh
        adc mR + 2
        sta linh
        lda rblo
        sta rl
        lda rbhi
        sta rh
        jmp @strc
@nocr:  ; The last step went past the region's end by rows of the old
        ; size.  Where the new step is under half of that (a rise beyond a
        ; crest or a dip), the rows past the end are scaled down by halves
        ; as the step is, or lines of the far road would come and go as the
        ; car moves; lin (the road's centre) follows the depth row.
        lda RKL,y
        asl
        sta t0
        lda RKH,y
        rol
        sta t1
        lda @kl + 1
        cmp t0
        lda @kh + 1
        sbc t1
        bcs :+
        jmp @kset
:       sec                             ; rows past the end
        lda rblo
        sbc rl
        sta t2
        lda rbhi
        sbc rh
        sta t3
:       lsr t3
        ror t2
        asl t0
        rol t1
        lda @kl + 1
        cmp t0
        lda @kh + 1
        sbc t1
        bcs :-
        lda rh                          ; the depth row; lin += (plat15 + B)
        sta mB                          ; * the whole rows it rises
        sec
        lda rblo
        sbc t2
        sta rl
        lda rbhi
        sbc t3
        sta rh
        sec
        sbc mB
        sta mB
        lda #0
        sta mB + 1
        clc
        lda plat15
        adc pl
        sta mA
        lda plat15 + 1
        adc ph
        sta mA + 1
        jsr mul16
        clc
        lda linf
        adc mR
        sta linf
        lda linl
        adc mR + 1
        sta linl
        lda linh
        adc mR + 2
        sta linh
        ldy ri
@kset:  lda RKL,y                       ; the depth step
        sta @kl + 1
        lda RKH,y
        sta @kh + 1
        sta @kh2 + 1
        lda RBL,y                       ; where it ends: rbreal the first
        sta rblo                        ; whole row at or past that
        cmp #1
        lda RBH,y
        sta rbhi
        adc #0
        cmp #3
        bcs :+
        lda #3
:       sta rbreal
        lda RL,y                        ; dL: the change of level
        sta t0
        sec
        sbc clev
        sta dlev
        lda t0
        sta clev
        clc                             ; its table
        adc #4
        tay
        lda cqt_lo,y
        sta @qtl + 1
        lda cqt_hi,y
        sta @qtl + 2
        lda cqh_lo,y
        sta @qth + 1
        lda cqh_hi,y
        sta @qth + 2
        lda dlev
        bne :+
        jmp @slope                      ; the same curve
:       ; The curve changes where the region starts, rb0 (8.8: the last
        ; region's end, or the window's bottom), not at this entry's row r:
        ; with that row the curve's start moved by up to a step from frame
        ; to frame, and the far road swung with it.  500 / rb0 and
        ; 500 / rb0^2: under row 31 from cuf and cu2f (eighths of a row),
        ; beyond from cu and cu2 (whole rows).
        ldy ri
        bne :+
        lda #0
        sta t2
        lda #ROW_BOT
        bne @rb0                        ; (always)
:       lda RBL - 1,y
        sta t2
        lda RBH - 1,y
@rb0:   sta t3
        cmp #31
        bcs @rbw
        lda t2                          ; (rb0 + 1/16) * 8
        adc #$10                        ; (carry clear)
        sta t0
        lda t3
        adc #0
        asl t0
        rol
        asl t0
        rol
        asl t0
        rol
        tay
        lda cu2f_lo,y
        sta t0
        lda cu2f_hi,y
        sta t1
        lda cuf_lo,y
        sta mB
        lda cuf_hi,y
        jmp @rbt
@rbw:   lda t2                          ; (rounded; rn reaches 160.6)
        cmp #$80
        lda t3
        adc #0
        cmp #ROW_BOT + 1
        bcc :+
        lda #ROW_BOT
:       tay
        lda cu2_lo,y
        sta t0
        lda cu2_hi,y
        sta t1
        lda cu_lo,y
        sta mB
        lda cu_hi,y
@rbt:   sta mB + 1
        sec                             ; t3.t2 = rb0 - r's whole row (lin's
        lda t3                          ; row): how far past it this entry is
        sbc rh
        sta t3
        bcs :+
        lda #0
        sta t2
        sta t3
:       ; lin += dL * 500 / rb0 (the A / r term's jump, so the road goes on
        ; where it was); B -= dL * 500 / rb0^2 (and its direction too), and
        ; lin += that * (rb0 - r): the new direction from rb0 on
        lda has_math
        bne :+
        jmp @xsoft
:       ldy #0                          ; (the maths unit, straight)
        lda dlev
        bpl :+
        dey
:       sta VICX_MATH_AL
        sty VICX_MATH_AH
        lda mB
        sta VICX_MATH_BL
        lda mB + 1
        sta VICX_MATH_BH
        lda #VICX_MATH_MULS
        sta VICX_MATH_OP
:       lda VICX_MATH_OP
        bmi :-
        clc
        lda linl
        adc VICX_MATH_R0
        sta linl
        lda linh
        adc VICX_MATH_R1
        sta linh
        lda t0
        sta VICX_MATH_BL
        lda t1
        sta VICX_MATH_BH
        lda #VICX_MATH_MULS
        sta VICX_MATH_OP
:       lda VICX_MATH_OP
        bmi :-
        sec
        lda pl
        sbc VICX_MATH_R0
        sta pl
        lda VICX_MATH_R0
        sta VICX_MATH_AL
        lda ph
        sbc VICX_MATH_R1
        sta ph
        lda VICX_MATH_R1
        sta VICX_MATH_AH
        lda t2
        sta VICX_MATH_BL
        lda t3
        sta VICX_MATH_BH
        lda #VICX_MATH_MULS
        sta VICX_MATH_OP
:       lda VICX_MATH_OP
        bmi :-
        clc
        lda linf
        adc VICX_MATH_R1
        sta linf
        lda linl
        adc VICX_MATH_R2
        sta linl
        lda linh
        adc VICX_MATH_R3
        sta linh
        jmp @slope
@xsoft: jsr @mdl
        clc
        lda linl
        adc mR
        sta linl
        lda linh
        adc mR + 1
        sta linh
        lda t0
        sta mB
        lda t1
        sta mB + 1
        jsr @mdl
        sec
        lda pl
        sbc mR
        sta pl
        lda ph
        sbc mR + 1
        sta ph
        lda mR
        sta mA
        lda mR + 1
        sta mA + 1
        lda t2
        sta mB
        lda t3
        sta mB + 1
        jsr mul16
        clc
        lda linf
        adc mR + 1
        sta linf
        lda linl
        adc mR + 2
        sta linl
        lda linh
        adc mR + 3
        sta linh
        jmp @slope
@mdl:   lda dlev                        ; mR = dL * mB
        sta mA
        ldy #0
        cmp #$80
        bcc :+
        dey
:       sty mA + 1
        jmp mul16
@slope: ldy ri
        lda RKH,y
        cmp #$FF
        bne @vis
        ; a hidden region: r goes to its end without a line, lin with it
        ; (-(plat15 + B) * its whole rows)
        lda rl
        cmp rblo
        lda rh
        sbc rbhi
        bcc @hnx                        ; (past it already)
        ldy #1
        sty pasthid
        lda rh
        sbc rbhi                        ; (carry set)
        sta mB
        lda #0
        sta mB + 1
        lda hid_hi                      ; the nearest one: for the objects
        bne :+
        lda rh
        sta hid_hi
        lda rbhi
        sta hid_lo
:       lda rblo
        sta rl
        lda rbhi
        sta rh
        cmp #3
        bcs :+
        jmp @end
:       clc
        lda plat15
        adc pl
        sta mA
        lda plat15 + 1
        adc ph
        sta mA + 1
        jsr mul16
        sec
        lda linf
        sbc mR
        sta linf
        lda linl
        sbc mR + 1
        sta linl
        lda linh
        sbc mR + 2
        sta linh
@hnx:   inc ri
        ldy ri
        jmp @kset
@vis:   ; dlin = -(plat15 + B) * the step's whole rows: lin stays at the
        ; whole row of r (the row shown, and the curve's A / r: out near
        ; the horizon a row is many pixels of A / r, and lin at r's
        ; fraction made the far road shake as the car moved); dlin2, a
        ; row more, where r's fraction borrows one.  (The car's place
        ; across the road and the curve's B, both times r.)
        clc
        lda plat15
        adc pl
        sta mA
        sta btv
        lda plat15 + 1
        adc ph
        sta mA + 1
        sta btv + 1
        ldy ri
        lda RKH,y
        sta mB
        lda #0
        sta mB + 1
        jsr mul16
        ldy #0                          ; (plat15 + B)'s sign
        lda btv + 1
        bpl :+
        dey
:       sty t0
        sec
        lda #0
        sbc mR
        sta @dl + 1
        lda #0
        sbc mR + 1
        sta @dh + 1
        lda #0
        sbc mR + 2
        sta @ds + 1
        sec
        lda @dl + 1
        sbc btv
        sta @dl2 + 1
        lda @dh + 1
        sbc btv + 1
        sta @dh2 + 1
        lda @ds + 1
        sbc t0
        sta @ds2 + 1
        inc ri
        lda stan                        ; still moving: where this region's
        beq @strc                       ; bands get under RACER_SBAND
        lda @kl + 1                     ; entries, by its step (stn)
        lsr
        lsr
        lsr
        sta t0
        lda @kh + 1
        cmp #8
        bcs @stf
        asl
        asl
        asl
        asl
        asl
        ora t0
        tay
        lda stn,y
        .byte $2C                       ; (BIT: skips the next)
@stf:   lda #$FF
        sta stan
@strc:  lda rh                          ; the stripes' end
        ldy stron
        beq @nxt
        cmp stan                        ; bands too thin to move: from here
        bcs :+                          ; the still pattern, one entry light,
        ldy #0                          ; one dark (stpar)
        sty stan
        ldy #$BD                        ; (LDA abs,X)
        sty @strp
        ldy #>stpar
        sty @strp + 2
:       cmp #SCUT
        bcs @nxt
        lda #0
        sta stron
        lda #>STR0
        sta @strp + 2
        txa                             ; the limit from here: the last
        beq @nxt                        ; entry's scroll X to start from
        tay
        dey
        lda #0
        sta lp
        lda @exl + 2
        sta lp + 1
        lda (lp),y
        sta pvl
        lda @exh + 2
        sta lp + 1
        lda (lp),y
        and #3                          ; (without the stripe bit)
        sta pvh
        lda @eyl + 2                    ; (and its row)
        sta lp + 1
        lda (lp),y
        clc
        adc YK,y
        sta prh
        lda #$4C                        ; JMP
        sta @lim
@nxt:   lda rbreal                      ; the next stop
        ldy stron
        beq @nx2
        cmp #SCUT
        bcs :+
        lda #SCUT
:       cmp stan
        bcs @nx2
        lda stan
@nx2:   sta rbn
        jmp @ent

; (slim, from build.py: the most an entry's centre moves from the last one
; above SCUT, r pixels, at least 2; snlim the same for a move to the left,
; 256 - it.)
.assert SCUT = SLIM_N, error, "slim is not SCUT long"

; --- maths: the maths unit where the build has it -----------------------------------

; mR = mA (signed) * mB (unsigned, under 32768).  Uses A, Y.
mul16:  lda has_math
        beq @soft
        lda mA
        sta VICX_MATH_AL
        lda mA + 1
        sta VICX_MATH_AH
        lda mB
        sta VICX_MATH_BL
        lda mB + 1
        sta VICX_MATH_BH
        lda #VICX_MATH_MULS
        sta VICX_MATH_OP
:       lda VICX_MATH_OP
        bmi :-
        lda VICX_MATH_R0
        sta mR
        lda VICX_MATH_R1
        sta mR + 1
        lda VICX_MATH_R2
        sta mR + 2
        lda VICX_MATH_R3
        sta mR + 3
        rts
@soft:  lda mA + 1
        sta sv                          ; the sign
        bpl :+
        sec
        lda #0
        sbc mA
        sta mA
        lda #0
        sbc mA + 1
        sta mA + 1
:       lda #0
        sta mR + 2
        sta mR + 3
        ldy #16
@bit:   lsr mB + 1
        ror mB
        bcc :+
        clc
        lda mR + 2
        adc mA
        sta mR + 2
        lda mR + 3
        adc mA + 1
        sta mR + 3
:       ror mR + 3
        ror mR + 2
        ror mR + 1
        ror mR
        dey
        bne @bit
        lda sv
        bpl :+
        sec
        ldy #0
        lda #0
        sbc mR
        sta mR
        lda #0
        sbc mR + 1
        sta mR + 1
        lda #0
        sbc mR + 2
        sta mR + 2
        lda #0
        sbc mR + 3
        sta mR + 3
:       rts

; A = the depth row of distance zb: 65535 / zb, at most 255.
recip:  lda has_math
        beq @soft
        lda #$FF
        sta VICX_MATH_AL
        sta VICX_MATH_AH
        lda zb
        sta VICX_MATH_BL
        lda zb + 1
        sta VICX_MATH_BH
        lda #VICX_MATH_DIVU
        sta VICX_MATH_OP
:       lda VICX_MATH_OP
        bmi :-
        lda VICX_MATH_QUOT + 1
        bne @max
        lda VICX_MATH_QUOT
        rts
@max:   lda #255
        rts
@soft:  lda zb + 1                      ; under 256: the nearest
        beq @max
        cmp #$10
        bcs @far
        sta t0                          ; under 4096: rn[zb / 16]
        lda zb
        lsr t0
        ror
        lsr t0
        ror
        lsr t0
        ror
        lsr t0
        ror
        tay
        lda rnf,y                       ; (rounded)
        cmp #$80
        lda rn,y
        adc #0
        rts
@far:   jsr rq16                        ; 16 times it, rounded
        clc
        adc #8
        bcc :+
        lda #$FF
:       lsr
        lsr
        lsr
        lsr
        rts

rand:   lda seed                        ; an 8-bit LFSR
        asl
        bcc :+
        eor #$1D
:       sta seed
        rts

.pushseg
.segment "HICODE"                       ; (CODE is full)
; t1:t0 = 2.25 * Y:A (8.8): a speed's distance a frame, units.  Uses A, Y, t2.
x25:    sta t0
        sty t1
        lsr t1                          ; / 4
        ror t0
        lsr t1
        ror t0
        asl                             ; + * 2
        sta t2
        tya
        rol
        tay
        clc
        lda t0
        adc t2
        sta t0
        tya
        adc t1
        sta t1
        rts
.popseg

; --- the player ---------------------------------------------------------------------

; One frame: speed, steering, the push out of the curve, the place on the
; track; the rival cars drive on.
physics:
        jsr cent_calc                   ; (the curve's push: this tick's)
.ifdef RACER_SPIN
        inc dbg_n                       ; test: a spin every 150 frames,
        lda dbg_n                       ; each the other way
        cmp #150
        bne :+
        lda #0
        sta dbg_n
        lda #50
        sta crash
        lda spin_dir
        eor #1
        sta spin_dir
:
.endif
        lda crash
        beq @drive
        dec crash
        lda #0                          ; (no sideways speed after it)
        sta stv
        lda spdh                        ; spinning: slowing down
        lsr
        lsr
        lsr
        sta t0
        sec
        lda spdl
        sbc #40
        sta spdl
        lda spdh
        sbc t0
        sta spdh
        bcc :+
        jmp @move
:
        lda #0
        sta spdl
        sta spdh
        jmp @move
@drive: lda joy
        and #JOY_FIRE | JOY_UP
        beq @noacc
        ldy spdh
        clc
        lda spdl
        adc acc_tab,y
        sta spdl
        bcc @lim
        inc spdh
        bne @lim
@noacc: lda joy
        and #JOY_DOWN
        beq :+
        lda gbrake                      ; braking (90; less in the wet)
        bne @sub
:       lda #8                          ; rolling
@sub:   sta t0
        sec
        lda spdl
        sbc t0
        sta spdl
        bcs @lim
        lda spdh
        beq :+
        dec spdh
        bne @lim
        beq @lim
:       lda #0
        sta spdl
@lim:   jsr nos_lim                     ; not past the top speed (nitro's)
        ; off the road (on the grass): slower
        lda plath
        bpl :+
        sec
        lda #0
        sbc platl
        sta t0
        lda #0
        sbc plath
        sta t1
        jmp @chk
:       lda platl
        sta t0
        lda plath
        sta t1
@chk:   lda t0
        cmp #<300
        lda t1
        sbc #>300
        bcc @steer
        lda spdh
        cmp #9
        bcc @steer
        sec
        lda spdl
        sbc #100
        sta spdl
        bcs @steer
        dec spdh
@steer: lda slide                       ; on ice or oil: no steering, the
        beq :+                          ; car slides on as it went
        dec slide
        jmp @sadd
:       lda spdh                        ; steering: faster at speed,
        beq @tz                         ; speed / 2 - speed / 16 + 1 a frame
        lsr
        sta t0
        lsr
        lsr
        lsr
        eor #$FF
        sec
        adc t0
        clc
        adc #1
        sta t0
        lda joy
        and #JOY_LEFT
        beq :+
        lda #0
        sec
        sbc t0
        jmp @tg
:       lda joy
        and #JOY_RIGHT
        beq @tz
        lda t0
        .byte $2C                       ; (BIT: skips the next)
@tz:    lda #0
@tg:    sta t1                          ; the sideways speed stv goes there
        sec                             ; by STVSTEP a frame (not at once:
        sbc stv                         ; twitchy)
        beq @sadd
        bmi @sdn
        cmp gstep                       ; (gstep: less in snow)
        bcc @snap
        lda stv
        clc
        adc gstep
        jmp @sst
@sdn:   cmp gstepn
        bcs @snap
        lda stv
        sec
        sbc gstep
        jmp @sst
@snap:  lda t1
@sst:   sta stv
@sadd:  lda stv
        beq @push
        ldx #0
        cmp #$80
        bcc :+
        dex
:       clc
        adc platl
        sta platl
        txa
        adc plath
        sta plath
@push:  sec                             ; the curve pushes the car out
        lda platl
        sbc cent
        sta platl
        lda plath
        sbc cent + 1
        sta plath
        jsr wx_push                     ; (more in the wet; A = plath)
        bmi @negc                       ; at most 600 either side
        lda platl
        cmp #<601
        lda plath
        sbc #>601
        bcc @move
        lda #<600
        sta platl
        lda #>600
        sta plath
        jmp @move
@negc:  lda platl
        cmp #<-600
        lda plath
        sbc #>-600
        bcs @move
        lda #<-600
        sta platl
        lda #>-600
        sta plath
@move:  lda spdl                        ; along the track: 2.25 speed
        ldy spdh
        jsr x25
        clc
        lda posf
        adc t0
        sta posf
        lda pos0
        adc t1
        sta pos0
        bcc :+
        inc pos1
        bne :+
        inc pos2
:       lda mp                          ; (a race: the world in mp_world)
        bne phy_tx
        ldx #NRIV - 1                   ; the rivals
:       lda o_spdl,x
        ldy o_spdh,x
        jsr x25
        clc
        lda o_zf,x
        adc t0
        sta o_zf,x
        lda o_z0,x
        adc t1
        sta o_z0,x
        bcc :+
        inc o_z1,x
        bne :+
        inc o_z2,x
:       dex
        bpl :--
        jsr traffic                     ; (lane changes)
phy_tx: jsr tick_x                      ; (jumps, checkpoints, objects, hits, ghost)
        lda hit_t
        beq :+
        dec hit_t
:       ; the clock: a second every fps_sec frames, while playing
        lda state
        cmp #ST_PLAY
        bne @nt
        inc tfr
        lda tfr
        cmp #TICK_HZ
        bcc @nt
        lda #0
        sta tfr
        lda tsec
        beq @nt
        dec tsec
@nt:    rts

; --- the game -------------------------------------------------------------------------

; The demo: the autopilot drives, PRESS FIRE flashes.
new_demo:
        lda #ST_DEMO
        sta state
        jsr mp_off
        jsr reset_run
        lda #$FF                        ; (a stick held from before: not new)
        sta mprev
        lda #OMENU                      ; (objects 13-15's slots: the panel)
        sta onmax
        lda #1
        jsr layout
        jmp panel_show

new_game:
        lda #ST_PLAY
        sta state
        jsr gh_seed                     ; (the game's dice: the ghost's game's)
        jsr reset_run
        lda #0                          ; (the panel's slots: objects again)
        sta panel_ok
        sta minfo
        lda #NOBJ
        sta onmax
        jsr song_set                    ; the song from its start
        jsr nos_new                     ; (nitro's charges; the weather)
        lda #0
        jsr layout
        lda #27                         ; (a stage: about 21 s at the top)
        sta tsec
        lda #<msg_go
        ldx #>msg_go
        jmp message

; Back to the start of the course, the first stage's colours, the rivals
; spread ahead, no roadside objects yet.
reset_run:
        lda #0
        sta posf
        sta pos0
        sta pos1
        sta pos2
        sta spdl
        sta spdh
        sta platl
        sta plath
        sta si
.ifdef RACER_POS
        lda #<(RACER_POS * 4)           ; (test: from this block)
        sta pos1
        lda #>(RACER_POS * 4)
        sta pos2
        lda #0
.endif
        sta crash
        sta hit_t
        sta tfr
        sta stage
        sta skyx
        sta skyx + 1
        sta skyx + 2
        sta score
        sta score + 1
        sta msg_t
        sta fade_t
        sta tgt
        sta tgt + 1
        lda #1
        sta tlane
        lda #0
        sta scen_si
.ifdef RACER_STAGE
        lda #RACER_STAGE                ; (test: a game from this stage)
        sta sstage
.endif
        lda sstage                      ; the stage chosen in the menu: its
        beq :+                          ; quarter of the lap, its colours
        sta pos2
        sta stage
:       jsr pal_stage
        ldx #NOBJ - 1                   ; no object, none shown last step
:       lda #0                          ; (else one would stay in the list,
        sta o_act,x                     ; showing whatever its slot holds now)
        sta o_vis,x
        lda #$FF
        sta o_size,x
        dex
        bpl :-
        lda #0
        sta lastn
        sta slide
        lda pos0                        ; the first hazard 12288 ahead
        sta haz_z
        lda pos1
        clc
        adc #$30
        sta haz_z + 1
        lda pos2
        adc #0
        sta haz_z + 2
        ldx #NRIV - 1
:       stx ob
        txa                             ; 3000 + 4096 i ahead
        asl
        asl
        asl
        asl
        sta t0
        lda #<3000
        sta o_z0,x
        lda t0
        clc
        adc #>3000
        sta o_z1,x
        lda #0
        sta o_z2,x
        jsr rival
        ldx ob
        dex
        bpl :-
        lda #<4096                      ; the first roadside objects
        sta scen_z
        lda #>4096
        sta scen_z + 1
        lda #0
        sta scen_z + 2
        rts

; (rival, a car of the traffic: with the weather's code, at $B200)

; A new lap quarter: CHECKPOINT, time, and the next stage's colours.
checkpoint:
        sta stage
        ldx mp                          ; (a race: mp_cp)
        beq :+
        jmp mp_cp
:       lda state                       ; (in a game: more time, CHECKPOINT;
        cmp #ST_PLAY                    ; the demo keeps its title)
        bne @fade
        jsr cp_time                     ; (less time each checkpoint; a nitro
                                        ; charge; the stage's weather)
@fade:  lda #16                         ; fade from the last stage's colours
        sta fade_t
        lda stage
        sec
        sbc #1
        and #3
        sta fade_s
        rts

; Each step: the fade, one of 16 palette copies from XRAM.
fade:   lda fade_t
        bne :+
        jmp fade_no
:
        dec fade_t
        lda #16                         ; step 1-16 of stage fade_s's 16
        sec
        sbc fade_t
        cmp #16
        bcc :+
        lda #15
:       sta t0
        lda fade_s                      ; FADE + (fade_s * 16 + step) * 384
        asl
        asl
        asl
        asl
        ora t0
        sta mA
        lda #0
        sta mA + 1
        lda #<384
        sta mB
        lda #>384
        sta mB + 1
        jsr mul16
        DMA_WAIT
        VICX_P0_SET VICX_DMADESC + VICX_D_SRC, VICX_STEP_1
        clc
        lda mR
        adc #<FADE
        sta VICX_P0_DATA
        lda mR + 1
        adc #>FADE
        sta VICX_P0_DATA
        lda mR + 2
        adc #^FADE
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        VICX_P0_SET VICX_DMADESC, VICX_STEP_1
        lda #VICX_DMA_COPY
        sta VICX_P0_DATA
        lda #VICX_DMA_SRC_XRAM | VICX_DMA_DST_VRAM
        sta VICX_P0_DATA
        VICX_P0_SET VICX_DMADESC + VICX_D_DST, VICX_STEP_1
        lda #<(VICX_PALETTE + 64)
        sta VICX_P0_DATA
        lda #>(VICX_PALETTE + 64)
        sta VICX_P0_DATA
        lda #^(VICX_PALETTE + 64)
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        lda #<384
        sta VICX_P0_DATA
        lda #>384
        sta VICX_P0_DATA
        VICX_P0_SET VICX_DMADESC + VICX_D_NEXT, VICX_STEP_1
        lda #VICX_DMA_NONE
        sta VICX_P0_DATA
        lda #0
        jsr dma_go
        lda fade_t                      ; (the last: the road wet or snowy
        bne fade_no                     ; again)
        jmp wx_road
fade_no:
        rts

; Show message A/X (16 screen codes) for a while.
message:
        sta pp
        stx pp + 1
        ldy #15
:       lda (pp),y
        sta HUDTXT + S_MSG * 8,y
        dey
        bpl :-
        lda #100
        sta msg_t
        rts

; The state: the clock, TIME UP, the demo's fire to start.
state_run:
        lda state
        cmp #ST_PLAY
        bne @nplay
.ifdef RACER_PLAY
        jsr pilot
.endif
        jsr nos_step                    ; (nitro: a double tap, or N)
        lda tsec
        bne @msg
        lda #ST_OVER
        sta state
        lda #0
        sta state_t
        jsr sc_over                     ; TIME UP, or NEW BEST SCORE
        jmp @msg
@nplay: cmp #ST_OVER
        bne @demo
        lda #0                          ; nothing pressed: coasting to a stop
        sta joy
        lda state_t
        clc
        adc dt
        sta state_t
        cmp #200
        bcc @msg
        jsr new_demo
        jmp @msg
@demo:  jsr menu_run                    ; the menu (fire on START: a game)
        lda state
        cmp #ST_DEMO
        bne @msg
        lda #0                          ; (no message: the panel has the title)
        sta msg_t
        jsr pilot
@msg:   lda stk
        and #JOY_FIRE
        sta fire_prev
        lda msg_t                       ; the message: on, blinking at the end
        beq @off
        sec
        sbc dt
        bcs :+
        lda #0
:       sta msg_t
        cmp #24
        bcs @on
        and #4
        beq @off
@on:    lda #VICX_S_ON
        bne :+
@off:   lda #0
:       ldy #S_MSG * 8 + VICX_S_YH
        sta (spt),y
        ldy #(S_MSG + 1) * 8 + VICX_S_YH
        sta (spt),y
        jmp panel_vis

; The autopilot (the demo; RACER_PLAY): full speed, and into the lane with
; the most room ahead.
pilot:  lda #JOY_FIRE
        sta joy
.ifdef RACER_DET
        rts                             ; (test: the stick held, no steering)
.endif
        lda #0                          ; room in each lane: the nearest car
        sta t0
        lda #$FF
        sta room
        sta room + 1
        sta room + 2
        ldx #NRIV - 1
@car:   lda o_act,x
        beq @nc
        sec
        lda o_z0,x
        sbc pos0
        lda o_z1,x
        sbc pos1
        sta t1
        lda o_z2,x
        sbc pos2
        bne @nc                         ; behind, or far
        lda t1
        cmp #$40                        ; 16384 at most
        bcs @nc
        ldy #2                          ; its lane
        lda o_lath,x
        bmi :+
        lda o_latl,x
        bne @ln
        dey
        bne @ln
:       ldy #0
@ln:    lda t1
        cmp room,y
        bcs @nc
        sta room,y
@nc:    dex
        bpl @car
        ldy tlane                       ; stay, unless another has more room
        lda room,y
        cmp #$18
        bcs @keep
        ldx #2
:       lda room,x
        cmp room,y
        bcc :+
        beq :+
        txa
        tay
:       dex
        bpl :--
        sty tlane
@keep:  ldy tlane
.ifdef RACER_PLAY
  .if RACER_PLAY = 2                    ; test: into the lane with the least room
        ldy #0
        ldx #2
:       lda room,x
        cmp room,y
        bcs :+
        txa
        tay
:       dex
        bpl :--
  .elseif RACER_PLAY = 3                ; test: on the grass, among the objects
        ldy #3
  .endif
.endif
        lda lane_lo,y                   ; steer to the lane, against the
        sec                             ; push of the curve
        sbc platl
        sta t0
        lda lane_hi,y
        sbc plath
        bmi @left
        bne @right
        lda t0
        cmp #12
        bcc @done
@right: lda joy
        ora #JOY_RIGHT
        sta joy
        rts
@left:  cmp #$FF
        bne :+
        lda t0
        cmp #<-12
        bcs @done
:       lda joy
        ora #JOY_LEFT
        sta joy
@done:  rts

; The sticks: port 2, and the keys W A S D and space.
sticks:
.ifdef RACER_PLAY
        lda #0
.else
        lda $DC00
        eor #$FF
        and #$1F
.endif
        sta stk
        lda #$FF
        sta $DC02
        lda #$FD                        ; column 1: W (bit 1) A (2) S (5)
        sta $DC00
        lda $DC01
        eor #$FF
        sta t0
        lda #$FB                        ; column 2: D (bit 2)
        sta $DC00
        lda $DC01
        eor #$FF
        sta t1
        lda #$7F                        ; column 7: space (bit 4)
        sta $DC00
        lda $DC01
        eor #$FF
        sta t2
        lda #0
        sta $DC02
.ifndef RACER_PLAY
        lda t0
        and #$02
        beq :+
        lda stk
        ora #JOY_UP
        sta stk
:       lda t0
        and #$04
        beq :+
        lda stk
        ora #JOY_LEFT
        sta stk
:       lda t0
        and #$20
        beq :+
        lda stk
        ora #JOY_DOWN
        sta stk
:       lda t1
        and #$04
        beq :+
        lda stk
        ora #JOY_RIGHT
        sta stk
:       lda t2
        and #$10
        beq :+
        lda stk
        ora #JOY_FIRE
        sta stk
:
.endif
        lda stk
        sta joy
        rts

; C = 1 when the key P has just gone down (column 5, row 1).  Uses A, X.
pkey:   lda #$FF
        sta $DC02
        lda #$DF
        sta $DC00
        lda $DC01
        ldx #0
        stx $DC02
        and #$02
        eor #$02                        ; 2: down
        tax
        lda p_was
        stx p_was
        eor #$02                        ; 2: it was up
        and p_was
        cmp #2
        rts

; --- collisions ------------------------------------------------------------------------
; (Checked in software each tick: tick_obj.)

; Hit object X.
hit:    inc hits
        lda #25
        sta hit_t
        lda o_kind,x
        cmp #OT_TRUCK + 1               ; (a car or a truck)
        bcs @scen
        lsr spdh                        ; half speed, and away from it
        ror spdl
        lda o_kind,x                    ; (a truck: a quarter)
        beq :+
        lsr spdh
        ror spdl
:
        lda #48
        sta t0
        lda #0
        sta t1
        lda platl
        cmp o_latl,x
        lda plath
        sbc o_lath,x
        bvc :+
        eor #$80
:       bpl :+
        lda #<-48
        sta t0
        lda #$FF
        sta t1
:       clc
        lda platl
        adc t0
        sta platl
        lda plath
        adc t1
        sta plath
        lda o_spdh,x                    ; and it goes faster
        cmp #20
        bcs :+
        adc #3
        sta o_spdh,x
:       rts
@scen:  lda plath                       ; a spin: the way it turns from
        asl                             ; the side of the road
        lda #0
        rol
        sta spin_dir
        lsr spdh                        ; a quarter of the speed, a spin
        ror spdl
        lsr spdh
        ror spdl
        lda #50
        sta crash
        sta hit_t
        lda #75                         ; and back into the nearest lane, clear
        sta hit_t                       ; of the roadside (or a stopped car
        lda #<LANE                      ; would hit the same object again and
        ldx #>LANE                      ; again)
        ldy plath
        bpl :+
        lda #<-LANE
        ldx #>-LANE
:       sta platl
        stx plath
        rts

; --- objects ------------------------------------------------------------------------------

; Rivals that fell behind come again far ahead; roadside objects appear
; ahead and go when passed.  Each object in view: its depth row, the entry
; it stands on, its place across, its size (a new size is copied to its
; spare slot); then the sprite table, nearest first.
objects:
        jsr ghost_upd                   ; (the ghost's place; spawning: tick_x)
        lda #0
        sta nvis
        sta nload
        ldx #NOBJ - 1
@obj:   stx ob
        lda o_act,x
        bne :+
        jmp @next
:       sec                             ; rel = z - pos
        lda o_z0,x
        sbc pos0
        sta zb
        lda o_z1,x
        sbc pos1
        sta zb + 1
        lda o_z2,x
        sbc pos2
        beq @ahead
        cmp #$FF
        bne @far
        jmp @hidden                     ; behind (tick_obj brings a rival back
@far:   jmp @hidden                     ; or frees the rest), far ahead
@ahead: lda zb + 1
        cmp #>ZFAR
        bcs @hidden
        lda zb
        cmp #<ZNEAR
        lda zb + 1
        sbc #>ZNEAR
        bcs :+
        jmp @hidden                     ; passed (tick_obj: ice, oil)
:       lda o_vis,x                     ; far and shown: every other step
        beq @proj                       ; (never two in a row without: where
        lda o_rr,x                      ; a crest hides the road, it would
        cmp #96                         ; float)
        bcs @proj
        txa
        eor frame_c
        and #1
        bne @proj
        lda zb                          ; (where it is, for the order)
        sta o_rel0,x
        lda zb + 1
        sta o_rel1,x
        jmp @vis
@proj:  PCALL project, 15
        bcs @hidden
        lda #1
        sta o_vis,x
@vis:   jmp @next                       ; (in view: o_vis)
@hidden:
        ldx ob
        lda #$FF
        sta o_size,x
        lda #0
        sta o_vis,x
@next:  ldx ob
        dex
        bmi :+
        jmp @obj
:
        ; the list: last step's order first, then the new ones, so that
        ; the sort has little to do
        lda #0
        sta nvis
        ldx #NOBJ - 1
:       sta o_in,x
        dex
        bpl :-
        ldy #0
@old:   cpy lastn
        bcs @new
        ldx order,y
        lda o_vis,x
        beq :+
        jsr @app
:       iny
        bne @old
@new:   ldx #NOBJ - 1
:       lda o_vis,x
        beq :+
        lda o_in,x
        bne :+
        jsr @app
:       dex
        bpl :--
        jmp @sort
@app:   lda #1                          ; append X
        sta o_in,x
        txa
        stx t0
        ldx nvis
        sta vis,x
        inc nvis
        ldx t0
        rts
@sort:  ; nearest first: an insertion sort on the distance
        ldx #1
@ins:   cpx nvis
        bcs @sorted
        lda vis,x
        sta t0
        txa
        tay
@sh:    cpy #0
        beq @put
        lda vis - 1,y
        sta t1
        stx t2
        tax
        lda o_rel0,x
        sta gp
        lda o_rel1,x
        sta gp + 1
        ldx t0
        lda o_rel0,x                    ; rel(t0) - rel(t1)
        cmp gp
        lda o_rel1,x
        sbc gp + 1
        ldx t2
        bcs @put                        ; the one before is nearer
        lda t1
        sta vis,y
        dey
        jmp @sh
@put:   lda t0
        sta vis,y
        inx
        bne @ins
@sorted:
        ldx nvis                        ; the order, for the next step
        stx lastn
        dex
        bmi :++
:       lda vis,x
        sta order,x
        dex
        bpl :-
:
        ; the table: entries S_OBJ on
        ldy #0
@ent:   cpy nvis
        bcs @offs
        sty t3
        ldx vis,y
        txa
        sta ent_obj,y
        tya                             ; ptr = the table + (S_OBJ + y) * 8
        asl
        asl
        asl
        clc
        adc #S_OBJ * 8
        sta ptr
        lda spt + 1
        sta ptr + 1
        ldy #0
        lda o_xl,x
        sta (ptr),y
        iny
        lda o_xh,x
        and #3
        ora o_code,x
        ora o_flip,x
        sta (ptr),y
        iny
        lda o_yl,x
        sta (ptr),y
        iny
        lda o_yh,x
        and #3
        ora #VICX_S_ON
        ora o_grp,x
        sta (ptr),y
        iny
        lda o_pl,x
        sta (ptr),y
        iny
        lda o_ph,x
        sta (ptr),y
        iny
        lda o_bank,x
        sta (ptr),y
        iny
        lda o_hits,x
        sta (ptr),y
        ldy t3
        iny
        bne @ent
@offs:  ldx bufw                        ; the rest off: those on last time
        lda onv,x                       ; this buffer was sent with
        sta t1
        lda nvis
        sta onv,x
@off:   cpy t1
        bcs :+
        sty t3
        tya
        asl
        asl
        asl
        adc #S_OBJ * 8 + VICX_S_YH
        tay
        lda #0
        sta (spt),y
        ldy t3
        iny
        bne @off
:       rts

; Rival X again, 18400-22300 ahead of the car.
ahead:  jsr sc_pass                     ; (points for passing it)
        jsr rand
        and #$0F
        clc
        adc #$48
        adc pos1
        sta o_z1,x
        lda pos2
        adc #0
        sta o_z2,x
        lda pos0
        sta o_z0,x
        jmp rival

; Roadside objects: while the next place (scen_z) is less than ZSPAWN
; ahead, what its segment has there: one object on a side, the sides in
; turn or both, then the next place, the segment's gap on.
spawn:  sec
        lda scen_z
        sbc pos0
        lda scen_z + 1
        sbc pos1
        sta t0
        lda scen_z + 2
        sbc pos2
        beq @near
        bmi @behind
        jmp @done                       ; far
@behind:
        lda pos1                        ; behind (no room for a while): from
        clc                             ; here on
        adc #4
        sta scen_z + 1
        lda pos2
        adc #0
        sta scen_z + 2
        jmp spawn
@near:  lda t0
        cmp #>ZSPAWN
        bcs @done
        ; the segment at scen_z (block in the lap)
        lda scen_z + 1
        lsr
        lsr
        sta t0
        lda scen_z + 2
        and #3
        asl
        asl
        asl
        asl
        asl
        asl
        ora t0
        sta t0
        ldx scen_si                     ; its segment: on from the last one
@sg:    txa
        tay
        iny
        cpy #NSEG
        bne :+
        lda t0                          ; the last: on until the lap wraps
        cmp seg_blk,x
        bcs @sgok
        ldx #0
        beq @sg
:       lda t0
        cmp seg_blk,y
        bcc @sgok
        tya
        tax
        jmp @sg
@sgok:  stx scen_si
        txa
        tay
        sty t1
        lda seg_kind,y
        cmp #$FF
        beq @adv
        lda seg_side,y                  ; the sides: 1 left, 2 right, 3 both
        cmp #3
        bne :+
        lda #1
        jsr place
        ldy t1
        lda #2
:       jsr place
@adv:   ldy t1
        lda seg_gap,y                   ; gap in units of 256
        clc
        adc scen_z + 1
        sta scen_z + 1
        bcs :+
        jmp spawn
:
        inc scen_z + 2
        beq :+
        jmp spawn
:
@done:  rts

; An object of segment t1's kind on side A (1 left, 2 right) at scen_z, in
; a free object; false (carry set) when there is none.
place:  sta t2
        ldx #NRIV
:       lda o_act,x
        beq @got
        inx
        cpx onmax
        bne :-
        rts
@got:   lda #0
        sta o_vis,x
        lda #1
        sta o_act,x
        ldy t1
        lda seg_kind,y
        and #$7F
        sta o_kind,x
        tay
        lda ot_bank,y
        sta o_bank,x
        lda #$FF
        sta o_size,x
        lda scen_z
        sta o_z0,x
        lda scen_z + 1
        sta o_z1,x
        lda scen_z + 2
        sta o_z2,x
        jsr rand                        ; 340-403 from the centre
        and #63
        clc
        adc #<340
        sta o_latl,x
        lda #>340
        sta o_lath,x
        lda o_kind,x                    ; a sign: flipped for curves to the
        cmp #OT_SIGN                    ; right (the segment's bit 7)
        bne :+
        ldy t1
        lda seg_kind,y
        and #$80
        lsr
        sta o_flip,x
        jmp @lat
:       lda #0                          ; others: mirrored on the left
        ldy t2
        cpy #1
        bne :+
        lda #VICX_S_FLIPX
:       sta o_flip,x
@lat:   lda t2
        cmp #1
        bne :+
        sec                             ; left: negative
        lda #0
        sbc o_latl,x
        sta o_latl,x
        lda #0
        sbc o_lath,x
        sta o_lath,x
:       rts

; Object X (distance zb, 0-ZFAR): its depth row, the entry it stands on,
; the screen place and size, the pattern copied if new.  Carry set: not
; in view.  Keeps X.
project:
        lda zb
        sta o_rel0,x
        lda zb + 1
        sta o_rel1,x
        jsr recip
        sta rr
        sta o_rr,x
        cmp #ROW_BOT + 12
        bcs @out
        cmp hid_hi                      ; behind a crest?
        bcs :+
        cmp hid_lo
        bcs @out
:       tay                             ; its size: too small to see?
        lda o_kind,x                    ; (vehicles: their own scale; a
        cmp #OT_PCAR + 1                ; spin's views too)
        bcc @veh
        cmp #OT_PSPIN
        bcc :+
@veh:   lda csz,y
        jmp @sz
:       lda ssz,y
@sz:    cmp #$FF
        bne :+
@out:   ldx ob
        sec
        rts
:       sta osz
        ; the entry: the first k with r(k) < rr (r(k) = EYL + YK, falling
        ; with k); first a guess, as if the road were flat
        lda #ROW_BOT
        sec
        sbc rr
        bcs :+
        lda #0
:       ldy eh                          ; / eh (3: about)
        cpy #2
        bcc @gd
        lsr
        cpy #3
        bne @gd
        sta t0                          ; x / 2 * 2/3: x/3 = x/4 + x/16 + x/64
        lsr
        lsr
        sta t1
        lsr
        lsr
        clc
        adc t1
        adc t0
        lsr
@gd:    cmp nent
        bcc :+
        lda nent
:       tay
@dn:    cpy #0                          ; down while r(k - 1) < rr
        beq @up
        dey
        lda (bx_eyl),y
        clc
        adc YK,y
        cmp rr
        bcc @dn
        iny
@up:    cpy nent                        ; up while r(k) >= rr
        bcs @found
        lda (bx_eyl),y
        clc
        adc YK,y
        cmp rr
        bcc @found
        iny
        bne @up
@found:
        cpy nent
        bcs @out                        ; past the horizon
        sty kk
        ; y: the line of the entry before (r there >= rr), or below the
        ; window's bottom
        cpy #0
        bne :+
        sec
        lda rr
        sbc #ROW_BOT
        clc
        adc scr_h
        sta o_yb
        lda scr_h + 1
        adc #0
        sta o_yb + 1
        jmp @x
:       dey
        lda YK,y
        clc
        adc #1
        sta o_yb
        lda #0
        adc #0
        sta o_yb + 1
        lda scr_h + 1                   ; (YK is a low byte: lines 256 on)
        beq @x
        lda YK,y
        cmp #17
        bcs @x
        inc o_yb + 1
@x:     ; the road's centre at that entry: 512 - scroll X
        ldy kk
        beq :+
        dey
:       lda (bx_exh),y
        and #3
        sta t1
        lda (bx_exl),y
        sta t0
        sec
        lda #<512
        sbc t0
        sta cxl
        lda #>512
        sbc t1
        sta cxh
        ; across: lat * 1.5 r / 256
        ldx ob
        lda o_latl,x
        sta mA
        lda o_lath,x
        sta mA + 1
        ldy rr
        lda rw,y
        sta mB
        lda #0
        sta mB + 1
        jsr mul16
        ldx ob
        clc
        lda cxl
        adc mR + 1
        sta cxl
        lda cxh
        adc mR + 2
        sta cxh
        ; the size
        lda osz
        sta t0
        lda o_kind,x                    ; t1 = kind * 8 + size
        asl
        asl
        asl
        ora t0
        sta t1
        lda t0
        cmp o_size,x
        bne @new
        lda o_kind,x                    ; (a spin: the view, a new kind)
        cmp o_lk,x
        beq @same
@new:   lda nload                       ; a new size, if this step can copy
        cmp #MAXLOAD
        bcs @old
        inc nload
        lda t0
        sta o_size,x
        lda o_kind,x
        sta o_lk,x
        jsr ent_get
        PCALL load_pat, 14
        jmp @same
@old:   lda o_size,x                    ; not this step: the old picture
        cmp #$FF
        bne :+
        jmp @out
:       sta t0
        lda o_lk,x
        asl
        asl
        asl
        ora t0
        sta t1
@same:  jsr ent_get
        lda e_code
        sta o_code,x
        lda o_bank,x                    ; (a long view: double width)
        and #<~VICX_S_DOUBLE
        ldy e_dbl
        beq :+
        ora #VICX_S_DOUBLE
:       sta o_bank,x
        ; x = centre - box / 2 (doubled: - box), y = bottom - box
        lda e_w
        ldy e_dbl
        bne :+
        lsr
:       sta t0
        sec
        lda cxl
        sbc t0
        sta o_xl,x
        lda cxh
        sbc #0
        sta o_xh,x
        sec
        lda o_yb
        sbc e_h
        sta o_yl,x
        lda o_yb + 1
        sbc #0
        sta o_yh,x
        ; near: it can collide
        lda #0
        sta o_grp,x
        sta o_hits,x
        lda o_rel1,x
        cmp #>ZHIT
        bcc :+
        bne @nogrp
        lda o_rel0,x
        cmp #<ZHIT
        bcs @nogrp
:       lda o_kind,x                    ; (ice and oil: hit nothing)
        cmp #OT_ICE
        bcs @nogrp
        lda #G_CAR << 4
        cpx #NRIV
        bcc :+
        lda #G_SCEN << 4
:       sta o_grp,x
        lda #G_PLAYER
        sta o_hits,x
@nogrp: clc
        rts

.pushseg
.segment "MPCODE"                       ; (copied to $8A00 at the start)
; Picture t1 (kind * 8 + size)'s entry into e_xl-e_dbl: from the object
; tables, or a spin's view's (OT_PSPIN on: sp_*, under the KERNAL, by
; (view - 1) * 8 + size).  Uses A, Y; keeps X.
ent_get:
        lda t1
        cmp #OT_PSPIN * 8
        bcs @sp
        tay
        lda os_xl,y
        sta e_xl
        lda os_xm,y
        sta e_xm
        lda os_xh,y
        sta e_xh
        lda os_code,y
        sta e_code
        lda os_w,y
        sta e_w
        lda os_h,y
        sta e_h
        lda os_ll,y
        sta e_ll
        lda os_lh,y
        sta e_lh
        lda #0
        sta e_dbl
        rts
@sp:    sbc #OT_PSPIN * 8
        tay
        lda sp_xl,y
        sta e_xl
        lda sp_xm,y
        sta e_xm
        lda sp_xh,y
        sta e_xh
        lda sp_code,y
        sta e_code
        lda sp_w,y
        sta e_w
        lda sp_h,y
        sta e_h
        lda sp_ll,y
        sta e_ll
        lda sp_lh,y
        sta e_lh
        lda sp_dbl,y
        sta e_dbl
        rts
.popseg

; Copy object X's pattern t1 (kind * 8 + size) from XRAM into its spare
; slot, and show that slot.  Keeps X.
load_pat:
        lda o_buf,x
        eor #1
        sta o_buf,x
        sta t2
        txa                             ; the slot: x * 2 + buf (0-31)
        asl
        ora t2
        sta t3
        lsr                             ; its pattern number: OBJ_V / 32 +
        lsr                             ; slot * 64
        clc
        adc #>(OBJ_V / 32)
        sta o_ph,x
        lda t3
        and #3
        tay
        lda quarter,y
        sta o_pl,x
        DMA_WAIT
        VICX_P0_SET VICX_DMADESC + 3 * 32 + VICX_D_SRC, VICX_STEP_1
        clc                             ; from OBJ + the pattern's offset
        lda e_xl                        ; (ent_get)
        adc #<OBJ
        sta VICX_P0_DATA
        lda e_xm
        adc #>OBJ
        sta VICX_P0_DATA
        lda e_xh
        adc #^OBJ
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        sta VICX_P0_DATA                ; to OBJ_V + slot * 2048
        lda t3
        asl
        asl
        asl
        sta VICX_P0_DATA
        lda #^OBJ_V
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        lda e_ll                        ; the pattern's bytes
        sta VICX_P0_DATA
        lda e_lh
        sta VICX_P0_DATA
        lda #3
        jmp dma_go

; Start descriptor A when the DMA is free, checked and started with the
; IRQs held off (an IRQ's copy, as a spin's, could start in between: a
; start while busy is ignored).  Uses A; keeps X and Y.
dma_go: sta dma_d
@w:     php
        sei
        lda VICX_DMA_CMD
        bmi @busy
        lda dma_d
        sta VICX_DMA_CMD
        plp
        rts
@busy:  plp
:       lda VICX_DMA_CMD
        bmi :-
        bpl @w

; The player's car: entries 7 and 8, the picture for the steering, a
; shake on the grass and in a spin.
car_sprite:
        lda #VICX_S_ON | (G_PLAYER << 4)
        ldy #S_CAR * 8 + VICX_S_YH
        sta (spt),y
        ldy #(S_CAR + 1) * 8 + VICX_S_YH
        sta (spt),y
        lda cbank                       ; (its colours: a race's slot's)
        ldy #S_CAR * 8 + VICX_S_ATTR
        sta (spt),y
        ldy #(S_CAR + 1) * 8 + VICX_S_ATTR
        sta (spt),y
        lda #G_CAR | G_SCEN
        ldy #S_CAR * 8 + VICX_S_HITS
        sta (spt),y
        ldy #(S_CAR + 1) * 8 + VICX_S_HITS
        sta (spt),y
        lda #<(192 - 64)
        ldy #S_CAR * 8 + VICX_S_XL
        sta (spt),y
        lda #<192
        ldy #(S_CAR + 1) * 8 + VICX_S_XL
        sta (spt),y
        ; y: the window's bottom - 66, a line up now and then at speed
        lda scr_h
        sec
        sbc #66
        sta t0
        lda spdh
        cmp #4
        bcc :+
        lda frame_c
        and #2
        beq :+
        dec t0
:       lda crash
        beq :+
        and #4
        beq :+
        dec t0
        dec t0
:       jsr jump_y                      ; (A: t0, up by the jump)
        ldy #S_CAR * 8 + VICX_S_YL
        sta (spt),y
        ldy #(S_CAR + 1) * 8 + VICX_S_YL
        sta (spt),y
        inc frame_c
        ; which picture: the stick, or in a spin the car turned (spin_k:
        ; 0-15, 22.5 degrees each; 0 the drawn car, 1-8 frames copied
        ; into P_CARL/P_CARR as this step's table is sent, 9-15 frames
        ; 7-1 mirrored)
        lda crash
        beq @nocr
        tay
        lda spin_k,y
        ldx spin_dir
        beq :+
        eor #$FF                        ; the other way: 16 - k
        clc
        adc #17
        and #15
:       tax
        beq @pic
        ldy #3
        cpx #9
        bcc :+
        txa                             ; 9-15: 16 - k, mirrored
        eor #$FF
        clc
        adc #17
        tax
        iny
:       sty t0
        cpx spin_ld
        beq :+
        stx spin_ld
        stx spin_req
:       lda spin_dbl,x
        beq @sp1
        lda cbank                       ; a long view: 128 pixels a half
        ora #VICX_S_DOUBLE
        ldy #S_CAR * 8 + VICX_S_ATTR
        sta (spt),y
        ldy #(S_CAR + 1) * 8 + VICX_S_ATTR
        sta (spt),y
        lda #<(192 - 128)
        ldy #S_CAR * 8 + VICX_S_XL
        sta (spt),y
@sp1:   ldx t0
        jmp @pic
@nocr:  lda spin_ld                     ; after a spin: the turning
        beq :+                          ; pictures back (copied as this
        lda #0                          ; step's table is sent)
        sta spin_ld
        lda #9
        sta spin_req
:       ldx #0
        lda joy
        and #JOY_LEFT
        beq :+
        ldx #1
:       lda joy
        and #JOY_RIGHT
        beq @pic
        ldx #2
@pic:   lda car_xh0,x
        ldy #S_CAR * 8 + VICX_S_XH
        sta (spt),y
        lda car_xh1,x
        ldy #(S_CAR + 1) * 8 + VICX_S_XH
        sta (spt),y
        lda car_p0,x
        ldy #S_CAR * 8 + VICX_S_PAT
        sta (spt),y
        lda car_p1,x
        ldy #(S_CAR + 1) * 8 + VICX_S_PAT
        sta (spt),y
        lda #>P_CAR0
        ldy #S_CAR * 8 + VICX_S_PAT + 1
        sta (spt),y
        ldy #(S_CAR + 1) * 8 + VICX_S_PAT + 1
        sta (spt),y
        rts

; --- text ------------------------------------------------------------------------------

; (From here on above $4000: racer.cfg keeps the VIC-II's idle byte,
; $3FFF, out of the program.)
.segment "HICODE"

; --- hazards ---------------------------------------------------------------------
; Ice (the snow stage) or oil (the others) lying in a lane, one every
; 6144-14080 units: while the next (haz_z) is less than ZSPAWN ahead, in a
; free object.  All from the game's own state and random numbers, so the
; same everywhere (for a game over the network, later).
hz_spawn:
        sec
        lda haz_z
        sbc pos0
        lda haz_z + 1
        sbc pos1
        sta t0
        lda haz_z + 2
        sbc pos2
        beq :+
        bmi @behind
        rts                             ; far
@behind:
        lda pos1                        ; (behind: from here on)
        clc
        adc #$20
        sta haz_z + 1
        lda pos2
        adc #0
        sta haz_z + 2
        rts
:       lda t0
        cmp #>ZSPAWN
        bcc :+
        rts
:       ldx #NRIV                       ; a free object
:       lda o_act,x
        beq @got
        inx
        cpx onmax
        bne :-
        jmp @next
@got:   lda #1
        sta o_act,x
        lda #0
        sta o_vis,x
        sta o_flip,x
        lda #$FF
        sta o_size,x
        lda #OT_OIL
        ldy stage
        cpy #2
        bne :+
        lda #OT_ICE
:       sta o_kind,x
        tay
        lda ot_bank,y
        sta o_bank,x
        lda haz_z
        sta o_z0,x
        lda haz_z + 1
        sta o_z1,x
        lda haz_z + 2
        sta o_z2,x
        jsr rand                        ; -16 to 15 off a lane's middle
        and #31
        sec
        sbc #16
        sta t0
        ldy #0
        bcs :+                          ; (borrow: negative)
        dey
:       sty t1
        jsr rand                        ; the lane: 0, 1 (twice as often), 2
        and #3
        cmp #3
        bne :+
        lda #1
:       tay
        clc
        lda lane_lo,y
        adc t0
        sta o_latl,x
        lda lane_hi,y
        adc t1
        sta o_lath,x
@next:  jsr rand                        ; the next: 24-55 x 256 on
        and #31
        clc
        adc #24
        adc haz_z + 1
        sta haz_z + 1
        bcc :+
        inc haz_z + 2
:       rts

; Hazard X passed under the car: within 36 across of the car (dead on), a
; spin as in a crash, at half the speed; within 70, a slide (no
; steering for 70 frames on ice, 50 on oil, the car drifting one way; oil
; also takes a quarter of the speed); within 100, its edge clipped: 20
; frames, half the drift, no speed lost.  Keeps X.
hz_r:   rts
hz_hit: lda lift + 1                     ; (in the air: over it)
        cmp #JUMP_HI
        bcs hz_r
        lda o_kind,x
        cmp #OT_ICE
        bcc hz_r
        sec                             ; |lat - plat| < 100
        lda o_latl,x
        sbc platl
        sta t0
        lda o_lath,x
        sbc plath
        bpl :+
        eor #$FF                        ; (negative: its complement, near
        sta t1                          ; enough for this)
        lda t0
        eor #$FF
        sta t0
        lda t1
:       bne @rts
        lda t0
        cmp #100
        bcs @rts
        cmp #36
        bcs @slide
        lda crash                       ; dead on: a spin
        bne @rts
        lda #50
        sta crash
        jsr rand
        and #1
        sta spin_dir
        lsr spdh
        ror spdl
        lda #0
        sta slide
        rts
@slide: lda slide
        bne @rts
        lda t0                          ; its edge (70-99): a short slide, a
        cmp #70                         ; gentle drift, no speed lost
        bcc @full
        lda #20
        sta slide
        jsr rand
        and #1
        tay
        lda hz_drift,y
        cmp #$80
        ror
        sta stv
        rts
@full:  lda #70
        ldy o_kind,x
        cpy #OT_ICE
        beq :+
        lda #50
:       sta slide
        jsr rand                        ; drifting left or right
        and #1
        tay
        lda hz_drift,y
        sta stv
        lda o_kind,x
        cmp #OT_OIL
        bne @rts
        lda spdh                        ; oil: a quarter of the speed off
        lsr
        lsr
        sta t0
        sec
        lda spdh
        sbc t0
        sta spdh
@rts:   rts

; --- fixed ticks -------------------------------------------------------------------
; The game runs in ticks of 1/50 s, whatever the frame rate: PAL a tick a
; frame, NTSC five ticks in six frames (the steps come every one to three
; frames).  In a tick (physics, then tick_x): the car, the traffic, jumps,
; checkpoints (the weather), the roadside objects and hazards placed and
; passed, the hits (in software: the chip's collision list depends on what
; was shown when), the clock, the ghost's recording.  Everything that rolls
; the game's dice (rand) or decides the game is in a tick, so the same
; ticks and sticks give the same game on any machine.  What is only to
; look at (the drawing, the fades, lightning, the drops) may go by steps.
TICK_HZ = 50

; X = this step's ticks (Z when none): 50 a second from dt frames; in a
; network race two a step of the relay's (net_ticks).
.pushseg
.segment "MPCODE"
; The network at a step's start (the main loop), the raster above the
; road: at 1 MHz the road's IRQs come late (its lines drawn shifted), so a
; step begun late (the road's IRQs running) polls next time.
net_step:
        lda nst
        beq :+
        lda inroad
        bne :+
        jmp net_poll
:       rts
.popseg

ticks:  lda nst
        beq ticks_n
        lda joy                         ; (this step's stick: the next INPUT)
        sta njoy
        lda nst
        cmp #NET_RACE
        bne ticks_n
        lda state                       ; (over: the menu when END comes)
        cmp #ST_OVER
        bne :+
        lda #0
        sta state_t
:       jsr net_ticks
        cpx #0
        rts
ticks_n:
        ldx #0
        ldy dt
@f:     lda tacc
        clc
        adc #TICK_HZ
@t:     cmp fps_sec
        bcc @nf
        sbc fps_sec
        inx
        bne @t
@nf:    sta tacc
        dey
        bne @f
        cpx #0
        rts

; The rest of a tick, after the car and the traffic (physics).
tick_x: jsr jump
        lda pos2                        ; the stage: the lap's quarter
        and #3
        cmp stage
        beq :+
        jsr checkpoint
:       lda mp                          ; (a race: this car's hits, mp_tick
        beq :+                          ; the rest)
        jmp mp_hits
:       jsr spawn
        jsr hz_spawn
        jsr tick_obj
        lda state
        cmp #ST_PLAY
        bne @r
        lda gt
        and #15
        bne :+
        jsr gh_rec
:       inc gt
        bne @r
        inc gt + 1
@r:     rts

; The objects this tick: a rival 4096 behind comes again far ahead; a
; roadside object passed goes (a hazard: under the car? hz_hit); one at the
; car (ZNEAR to ZSOFT ahead, near enough across) is hit.  Not the ghost.
ZSOFT   = 640
tick_obj:
        ldx #NOBJ - 1
@o:     lda o_act,x
        beq @skip
        cpx #GH
        bne @go
        lda gh_on
        beq @go
@skip:  jmp @n
@go:    sec                             ; rel = z - pos
        lda o_z0,x
        sbc pos0
        sta zb
        lda o_z1,x
        sbc pos1
        sta zb + 1
        lda o_z2,x
        sbc pos2
        beq @near
        bpl @n                          ; far ahead
        cpx #NRIV                       ; behind
        bcs @gone
        cmp #$FF
        bne @back
        lda zb + 1
        cmp #$F0
        bcs @n
@back:  jsr ahead                       ; (keeps X)
        jmp @n
@near:  lda zb
        cmp #<ZNEAR
        lda zb + 1
        sbc #>ZNEAR
        bcs @at
        cpx #NRIV                       ; passed: a rival drives on
        bcc @n
        jsr hz_hit                      ; (keeps X)
@gone:  lda #0
        sta o_act,x
        sta o_vis,x
        lda #$FF
        sta o_size,x
        bne @n
@at:    lda zb
        cmp #<ZSOFT
        lda zb + 1
        sbc #>ZSOFT
        bcs @n
        lda hit_t
        bne @n
        lda o_kind,x
        cmp #OT_ICE
        bcs @n
        sec                             ; |lat - plat|
        lda o_latl,x
        sbc platl
        sta t0
        lda o_lath,x
        sbc plath
        bpl :+
        eor #$FF
        sta t1
        lda t0
        eor #$FF
        sta t0
        lda t1
:       bne @n
        lda #88                         ; (a car or truck: 88 across, the rest 70)
        cpx #NRIV
        bcc :+
        lda #70
:       cmp t0
        bcc @n
        beq @n
        stx ob                          ; (hit: X lost)
        jsr hit
        ldx ob
@n:     dex
        bmi :+
        jmp @o
:       rts

; --- the ghost ---------------------------------------------------------------------
; A game is recorded (every 16 ticks: the camera's place, 3 bytes, and the
; car's across / 8) into one of two 3 KB buffers (the loader's, free once
; the data is in), 768 places: 4.1 minutes.  A game with a new best score
; becomes the ghost: in the next game from the same stage it drives again,
; in object GH (the panel's slot in the menu: so only in a game), between
; its places by the tick, a pale car (bank 15) that hits nothing.
GH      = NOBJ - 1
GH_A    = $6100
GH_B    = $6D00
GH_MAX  = 768                   ; (a multiple of 256: gh_rec's test)
.assert GH_A + GH_MAX * 4 <= GH_B .and GH_B + GH_MAX * 4 <= $7B00, error, "the ghost's buffers run into XCODE"

; Before a game: its dice (seed) from the ghost's game when there is a
; ghost from this stage (the same traffic and weather), else anew.
gh_seed:
        jsr mp_off                      ; (a game alone)
        jsr gh_ok
        bcc :+
        lda gh_sd
        bne @s
:       jsr vrand
        ora #1                          ; (0 would stay 0)
@s:     sta seed
        sta rec_sd
        rts

; C set when there is a ghost from this stage.
.ifdef RACER_GHOST
gh_ok:  lda #1                          ; (test: GHOST ON)
        sta opt_gh
.else
gh_ok:
.endif
        lda opt_gh                      ; (GHOST ON in the options)
        beq @no
        lda gh_n + 1                    ; 2 places at least
        bne :+
        lda gh_n
        cmp #2
        bcc @no
:       lda gh_st
        cmp sstage
        bne @no
        sec
        rts
@no:    clc
        rts

; A game's start: record into the buffer the ghost does not use; the ghost
; on if there is one from this stage (its object kept from the rest).
gh_new: lda #0
        sta gt
        sta gt + 1
        sta rec_n
        sta rec_n + 1
        sta gh_on
        lda #>GH_A
        ldx gh_bh
        cpx #>GH_A
        bne :+
        lda #>GH_B
:       sta rec_bh
        jsr gh_ok
        bcc @no
        lda #1
        sta gh_on
        lda #GH
        sta onmax
        lda #0
        sta o_act + GH
        sta o_vis + GH
        lda #$FF
        sta o_size + GH
@no:    rts

; The game over: a new best (C set): this game the ghost.  The ghost off.
gh_end: bcc :+
        lda rec_bh
        sta gh_bh
        lda rec_n
        sta gh_n
        lda rec_n + 1
        sta gh_n + 1
        lda sstage
        sta gh_st
        lda rec_sd
        sta gh_sd
:       lda #0
        sta gh_on
        sta o_act + GH
        sta o_vis + GH
        rts

; Every 16 ticks of a game: the place.
gh_rec: lda rec_n + 1
        cmp #>GH_MAX
        bcs @r
        lda rec_n                       ; ptr = the buffer + rec_n * 4
        asl
        sta ptr
        lda rec_n + 1
        rol
        asl ptr
        rol
        adc rec_bh
        sta ptr + 1
        lda platl                       ; across / 8
        sta t0
        lda plath
        ldx #3
:       cmp #$80
        ror
        ror t0
        dex
        bne :-
        ldy #0
        lda pos0
        sta (ptr),y
        iny
        lda pos1
        sta (ptr),y
        iny
        lda pos2
        sta (ptr),y
        iny
        lda t0
        sta (ptr),y
        inc rec_n
        bne @r
        inc rec_n + 1
@r:     rts

.segment "WXCODE"                       ; (MAIN is full: at $B200)
; Each step (objects): the ghost's object at its place now, 410 units on
; from its camera (where its car was), between two places by the tick.
ghost_upd:
        lda mp                          ; (a race: the other cars)
        beq :+
        jmp mp_draw
:       lda gh_on
        bne :+
        rts
:       lda gt + 1                      ; i = gt / 16
        sta t1
        lda gt
        lsr t1
        ror
        lsr t1
        ror
        lsr t1
        ror
        lsr t1
        ror
        sta t0
        clc                             ; the last pair?  i + 1 < gh_n
        adc #1
        tay
        lda t1
        adc #0
        cmp gh_n + 1
        bcc @ok
        bne @end
        cpy gh_n
        bcc @ok
@end:   lda #0                          ; (its game ran out)
        sta o_act + GH
        sta o_vis + GH
        rts
@ok:    lda t0                          ; ptr = the ghost's buffer + i * 4
        asl
        sta ptr
        lda t1
        rol
        asl ptr
        rol
        adc gh_bh
        sta ptr + 1
        lda gt                          ; mB = the tick in between (0-15)
        and #15
        sta mB
        lda #0
        sta mB + 1
        ldy #4                          ; mA = the step along (16 bits)
        lda (ptr),y
        ldy #0
        sec
        sbc (ptr),y
        sta mA
        ldy #5
        lda (ptr),y
        ldy #1
        sbc (ptr),y
        sta mA + 1
        jsr mul16                       ; z = place + step * t / 16 + 410
        lda mR + 1
        sta t1
        lda mR
        ldx #4
:       lsr t1
        ror
        dex
        bne :-
        ldy #0
        clc
        adc (ptr),y
        sta t0
        iny
        lda (ptr),y
        adc t1
        sta t1
        iny
        lda (ptr),y
        adc #0
        sta t2
        clc
        lda t0
        adc #<410
        sta o_z0 + GH
        lda t1
        adc #>410
        sta o_z1 + GH
        lda t2
        adc #0
        sta o_z2 + GH
        ldy #7                          ; across: (16 a + (b - a) t) / 2, a and
        lda (ptr),y                     ; b the places' across / 8
        ldy #3
        sec
        sbc (ptr),y
        sta mA
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx mA + 1
        jsr mul16
        ldy #3                          ; 16 a
        lda (ptr),y
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx t1
        ldx #4
:       asl
        rol t1
        dex
        bne :-
        clc
        adc mR
        sta t0
        lda t1
        adc mR + 1
        cmp #$80
        ror
        ror t0
        sta o_lath + GH
        lda t0
        sta o_latl + GH
        lda #1
        sta o_act + GH
        lda #OT_PCAR                    ; (the player's car, in the ghost's
        sta o_kind + GH                 ; colours)
        lda #15
        sta o_bank + GH
        lda #0
        sta o_flip + GH
        sta o_zf + GH
        rts

.segment "HICODE"

.segment "MPCODE"
; --- the race: 2-4 players ---------------------------------------------------------
; (This code runs at $8A00: MPCODE, copied there at the start.)

; A tick: the car's physics, or in a race every car's.
; A race: 2-4 cars on one course, each machine showing its own (lcar).
; Every machine runs every car, the same way (the game's dice, the same
; sticks at the same ticks): each car's state is a record in cars, swapped
; into the variables the single-player code uses (swap_in, swap_out), so
; physics runs once per car per tick unchanged; then the world's tick
; (mp_world: the traffic, the objects placed ahead of the leader and gone
; behind the last car), the cars against each other (mp_bumps) and the
; finish (mp_finish).  Laps: RACE_LAPS, the first over the line wins.
; Dry: the weather's dice are per checkpoint in a game; not in a race yet.
JOY_NOS = $20                   ; (the stick byte's bit 5: N, nitro)
MP_BOT  = $40                   ; (bit 6: the bot drives this car)
R_POS0  = 1                     ; a record's bytes (mzp's order, then car_v)
R_POS1  = 2
R_POS2  = 3
R_SPDH  = 5
R_PLATL = 6
R_PLATH = 7
R_HIT   = CVZ + hit_t - car_v
R_CRASH = CVZ + crash - car_v
R_SPIN  = CVZ + spin_dir - car_v

; A tick: the car's physics, or in a race every car's.
tick_one:
        lda mp
        bne mp_tick
        jmp physics

mp_tick:
        lda nst                         ; a network race: the relay's sticks,
        cmp #NET_RACE                   ; a row a step (two ticks)
        bne @loc
        lda mtk
        eor #1
        sta mtk
        beq :+
        jsr net_row
:       ldx #0                          ; (a stick of $40: the bot drives it,
:       lda mbt,x                       ; as for a car with no player)
        beq :+
        jsr mp_bot
:       inx
        cpx ncars
        bne :--
        jmp @play
@loc:   lda joy                         ; this machine's stick (its car is in
        sta ljoy                        ; the variables between ticks)
        lda #$EF                        ; N: nitro
        jsr krow
        and #$80
        beq :+
        lda ljoy
        ora #JOY_NOS
        sta ljoy
:       ldx #0                          ; every car's stick
:       jsr mp_input
        inx
        cpx ncars
        bne :-
@play:  ldx #0
@c:     stx mcur
        jsr swap_in
        ldx mcur
        lda minp,x
        ldy fin,x                       ; (over the line: coasting)
        beq :+
        lda #0
:       sta joy
        jsr mp_nos
        ldx stage                       ; the grip: its own stage's weather
        ldy rwk,x
        jsr wx_grip
        jsr physics
        lda #99                         ; (no clock in a race)
        sta tsec
        ldx mcur
        jsr swap_out
        ldx mcur
        inx
        cpx ncars
        bne @c
        jsr mp_world
        jsr mp_bumps
        jsr mp_finish
        inc gt
        bne :+
        inc gt + 1
:
.ifdef RACER_SUM
        lda gt                          ; (test: at tick RACER_SUM the cars'
        cmp #<RACER_SUM                 ; checksum is the exit code)
        bne :++
        lda gt + 1
        cmp #>RACER_SUM
        bne :++
        lda #0                          ; (the sum of the records' bytes)
        tax
:       clc
        adc cars,x
        inx
        cpx #MAXCAR * CVN
        bne :-
        sta sumv
        ora #$80                        ; (never 1: VICE's code at its cycle
        sta $D7FF                       ; limit)
:
.endif
        ldx lcar                        ; (this machine's car back)
        jmp swap_in

; Car X's stick this tick (minp): this machine's, or a bot's (a car with
; no player: full speed, kept in its lane).
mp_input:
        cpx lcar
        bne @bot
        lda ljoy
        sta minp,x
        rts
@bot:
mp_bot: ldy car_ofs,x
        sec                             ; across - its lane
        lda cars + R_PLATL,y
        sbc bot_l,x
        sta mk
        lda cars + R_PLATH,y
        sbc bot_h,x
        bmi @neg
        bne @left
        lda mk
        cmp #12
        bcc @put
@left:  lda #JOY_FIRE | JOY_LEFT
        bne @set
@neg:   cmp #$FF
        bne @right
        lda mk
        cmp #<-12
        bcs @put
@right: lda #JOY_FIRE | JOY_RIGHT
        bne @set
@put:   lda #JOY_FIRE
@set:   sta minp,x
        rts

; Car X's record into the variables, and back (X: the car; uses A, X, Y).
swap_in:
        lda car_ofs,x
        tax
        ldy #0
@z:     sty msw
        lda mzp,y
        tay
        lda cars,x
        sta a:0,y
        inx
        ldy msw
        iny
        cpy #CVZ
        bne @z
        ldy #0
:       lda cars,x
        sta car_v,y
        inx
        iny
        cpy #CVN - CVZ
        bne :-
        rts
swap_out:
        lda car_ofs,x
        tax
        ldy #0
@z:     sty msw
        lda mzp,y
        tay
        lda a:0,y
        sta cars,x
        inx
        ldy msw
        iny
        cpy #CVZ
        bne @z
        ldy #0
:       lda car_v,y
        sta cars,x
        inx
        iny
        cpy #CVN - CVZ
        bne :-
        rts

; Nitro by the tick for the car in play: N (the stick's bit 5) or a
; double tap of fire, in ticks.
mp_nos: lda tap_t
        beq :+
        dec tap_t
:       lda joy
        and #JOY_NOS
        bne @go
        lda joy
        and #JOY_FIRE
        tax
        eor f_was
        beq @r
        stx f_was
        txa
        beq @rel
        lda tap_t
        beq @r
        lda #0
        sta tap_t
        beq @go
@rel:   lda spdh
        cmp #8
        bcc @r
        lda #NOS_TAP
        sta tap_t
@r:     rts
@go:    lda nos_n
        beq @r
        lda nos_t
        bne @r
        lda crash
        bne @r
        lda hit_t
        cmp #20
        bcs @r
        dec nos_n
        lda #NOS_T
        sta nos_t
        lda mcur
        cmp lcar
        bne @r
        lda #<msg_nos
        ldx #>msg_nos
        jmp message

; A checkpoint in a race (stage set): a nitro charge; for this machine's
; car the colours' fade, and LAP n at the line.
mp_cp:  lda nos_n
        cmp #NOS_MAX
        bcs :+
        inc nos_n
:       lda mcur
        cmp lcar
        bne @r
        lda #16
        sta fade_t
        lda stage
        sec
        sbc #1
        and #3
        sta fade_s
        jsr mp_wx_show                  ; (the new stage's weather)
        lda stage
        bne @r
        ldy #15                         ; LAP n
:       lda msg_lap,y
        sta msg_buf,y
        dey
        bpl :-
        lda pos2
        lsr
        lsr
        clc
        adc #$31
        cmp #$31 + RACE_LAPS            ; (past the last: the finish says it)
        bcs @r
        sta msg_buf + 10
        lda #<msg_buf
        ldx #>msg_buf
        jmp message
@r:     rts

; The car in play against the objects (its tick): one at it (ZNEAR to
; ZSOFT ahead, near across) is hit; ice or oil it just passed (ZNEAR - 128
; to ZNEAR: a tick moves it less than 128) acts.
mp_hits:
        ldx onmax
        dex
@o:     lda o_act,x
        beq @n
        sec
        lda o_z0,x
        sbc pos0
        sta zb
        lda o_z1,x
        sbc pos1
        sta zb + 1
        lda o_z2,x
        sbc pos2
        bne @n
        lda zb
        cmp #<ZNEAR
        lda zb + 1
        sbc #>ZNEAR
        bcs @at
        lda zb
        cmp #<(ZNEAR - 128)
        lda zb + 1
        sbc #>(ZNEAR - 128)
        bcc @n
        lda o_kind,x
        cmp #OT_ICE
        bcc @n
        jsr hz_hit                      ; (keeps X)
        jmp @n
@at:    lda zb
        cmp #<ZSOFT
        lda zb + 1
        sbc #>ZSOFT
        bcs @n
        lda hit_t
        bne @n
        lda o_kind,x
        cmp #OT_ICE
        bcs @n
        sec                             ; |lat - plat|
        lda o_latl,x
        sbc platl
        sta t0
        lda o_lath,x
        sbc plath
        bpl :+
        eor #$FF
        sta t1
        lda t0
        eor #$FF
        sta t0
        lda t1
:       bne @n
        lda #88
        cpx #NRIV
        bcc :+
        lda #70
:       cmp t0
        bcc @n
        beq @n
        stx ob
        jsr hit
        ldx ob
@n:     dex
        bmi :+
        jmp @o
:       rts

; The world's tick: the traffic drives; objects placed ahead of the leader
; (its place in pos0-2 for spawn, hz_spawn; mp_rv's car's for ahead: the
; car variables are this machine's again after it), gone behind the last
; car; a rival comes back ahead of its own car (mp_rv).
mp_world:
        ldx #NRIV - 1
@r:     lda o_spdl,x
        ldy o_spdh,x
        jsr x25
        clc
        lda o_zf,x
        adc t0
        sta o_zf,x
        lda o_z0,x
        adc t1
        sta o_z0,x
        bcc :+
        inc o_z1,x
        bne :+
        inc o_z2,x
:       dex
        bpl @r
        jsr traffic
        jsr mp_ends
        ldy mlead
        lda cars + R_POS0,y
        sta pos0
        lda cars + R_POS1,y
        sta pos1
        lda cars + R_POS2,y
        sta pos2
        jsr spawn
        jsr hz_spawn
        ldy mtrail
        lda cars + R_POS0,y
        sta mpz
        lda cars + R_POS1,y
        sta mpz + 1
        lda cars + R_POS2,y
        sta mpz + 2
        ldx onmax
        dex
@o:     lda o_act,x
        beq @n
        cpx #NRIV                       ; (the traffic: mp_rv)
        bcs :+
        jsr mp_rv                       ; (keeps X)
        jmp @n
:       sec
        lda o_z0,x
        sbc mpz
        sta zb
        lda o_z1,x
        sbc mpz + 1
        sta zb + 1
        lda o_z2,x
        sbc mpz + 2
        beq @near
        bpl @n
        bmi @gone
@near:  lda zb
        cmp #<(ZNEAR - 128)
        lda zb + 1
        sbc #>(ZNEAR - 128)
        bcs @n
@gone:  lda #0
        sta o_act,x
        sta o_vis,x
        lda #$FF
        sta o_size,x
@n:     dex
        bpl @o
        rts

.pushseg
.segment "WXCODE"                       ; (MPCODE and XCODE are full; with
                                        ; the traffic's code, at $B200)
; Rival X in a race: the traffic is shared out among the cars someone
; drives (mp_isp: not a bot's, which no one watches), X mod their number
; the one it belongs to. In sight of one of them (4096 behind it to $4800
; ahead, where ahead places it) it stays; else, once behind its own car,
; it comes back ahead of that car. (Before: back ahead of the leader only
; when behind the last car, so with the cars far apart it was spread over
; the gap: little of it near a player well ahead of a bot.) Keeps X.
mp_rv:  lda #0
        sta mrn                         ; (the cars someone drives)
        tay
@c:     jsr mp_isp
        bne @nx
        inc mrn
        sty mrc
        lda car_ofs,y
        tay
        sec
        lda o_z0,x
        sbc cars + R_POS0,y
        lda o_z1,x
        sbc cars + R_POS1,y
        sta t1
        lda o_z2,x
        sbc cars + R_POS2,y
        beq @fwd
        cmp #$FF                        ; behind, less than 64K: in sight from
        bne @ns                         ; 4096 behind
        lda t1
        cmp #$F0
        bcs @r
        bcc @ns
@fwd:   lda t1                          ; ahead: in sight to $4800
        cmp #$48
        bcc @r
@ns:    ldy mrc
@nx:    iny
        cpy ncars
        bne @c
        lda mrn                         ; in sight of none: its car, the
        beq @r                          ; (X mod mrn)th of them
        txa
:       cmp mrn
        bcc :+
        sbc mrn
        bcs :-
:       sta mrc
        ldy #$FF
:       iny
        jsr mp_isp
        bne :-
        dec mrc
        bpl :-
        lda car_ofs,y
        tay
        sec                             ; behind it?
        lda o_z0,x
        sbc cars + R_POS0,y
        lda o_z1,x
        sbc cars + R_POS1,y
        lda o_z2,x
        sbc cars + R_POS2,y
        bpl @r
        lda cars + R_POS0,y             ; ahead of it again
        sta pos0
        lda cars + R_POS1,y
        sta pos1
        lda cars + R_POS2,y
        sta pos2
        jmp ahead
@r:     rts
m_nouci:   SCR " TURN UCI ON    "      ; (the lobby's: MPCODE is full)

; Each step in the lobby or a race (net_poll, at full speed): the seconds
; since the relay last spoke (on_read sets them to 0).  The lobby: from
; NOREPLY_S on, NO REPLY and them on the first line.  A race: at LOST_S
; the relay is gone (restarted, or the network is), and the steps every
; C64 waits for will not come: the menu, MULTIPLAYER's lines with RELAY
; LOST on the last (until JOIN RACE; the demo shows no messages).
LOST_S = 10
net_wait:
        lda nwf
        clc
        adc dt
        sta nwf
        cmp fps_sec
        bcc @r
        sbc fps_sec
        sta nwf
        lda nws
        cmp #99
        bcs :+
        inc nws
:       lda nst
        cmp #NET_RACE
        beq @race
        lda nws
        cmp #NOREPLY_S
        bcc @r
        lda #<m_norep
        ldx #>m_norep
        jsr lob_line0
        lda nws
        jsr two
        stx mlob + 12
        sta mlob + 13
@r:     rts
@race:  lda nws
        cmp #LOST_S
        bcc @r
        jsr net_quit
        jsr new_demo
        ldx #15
:       lda m_lost,x
        sta mtpl3 + 64,x
        dex
        bpl :-
        rts
m_lost:     SCR "   RELAY LOST   "
.popseg
.pushseg
.segment "CODE"
m_nonet:   SCR " CANNOT CONNECT "      ; (the lobby's: MPCODE is full)
.popseg

.pushseg
.segment "XCODE"                        ; (WXCODE is full)
; Car Y is someone's (Z set): in a network race one the relay gives no
; bot's stick (mbt), else this machine's (the others: bots). Keeps X, Y.
mp_isp: lda nst
        cmp #NET_RACE
        bne :+
        lda mbt,y
        rts
:       cpy lcar
        rts
.popseg

; mlead, mtrail: the records (offsets) of the car furthest on and the last.
mp_ends:
        lda #0
        sta mlead
        sta mtrail
        ldx #1
@c:     cpx ncars
        bcs @r
        ldy car_ofs,x
        stx mk
        ldx mlead                       ; further than the leader?
        lda cars + R_POS0,x
        cmp cars + R_POS0,y
        lda cars + R_POS1,x
        sbc cars + R_POS1,y
        lda cars + R_POS2,x
        sbc cars + R_POS2,y
        bcs :+
        sty mlead
:       ldx mtrail                      ; behind the last?
        lda cars + R_POS0,y
        cmp cars + R_POS0,x
        lda cars + R_POS1,y
        sbc cars + R_POS1,x
        lda cars + R_POS2,y
        sbc cars + R_POS2,x
        bcs :+
        sty mtrail
:       ldx mk
        inx
        bne @c
@r:     rts

; The cars against each other: two within 300 along and 100 across bump
; (once in 12 ticks): pushed 24 apart, the one behind an eighth slower.
mp_bumps:
        lda #0
        sta mbp
@p:     lda mbp
        clc
        adc #1
        sta mbq
@q:     lda mbq
        cmp ncars
        bcc :+
        jmp @np
:       ldx mbp
        ldy mbq
        lda car_ofs,y
        tay
        lda car_ofs,x
        tax
        lda cars + R_HIT,x              ; (not again at once)
        ora cars + R_HIT,y
        bne @nq
        sec                             ; along: p - q
        lda cars + R_POS0,x
        sbc cars + R_POS0,y
        sta mdz
        lda cars + R_POS1,x
        sbc cars + R_POS1,y
        sta mdz + 1
        lda cars + R_POS2,x
        sbc cars + R_POS2,y
        beq @pos
        cmp #$FF
        bne @nq
        lda mdz                         ; q ahead: within 300?
        cmp #<-300
        lda mdz + 1
        sbc #>-300
        bcc @nq
        bcs @lat
@pos:   lda mdz
        cmp #<300
        lda mdz + 1
        sbc #>300
        bcs @nq
@lat:   sec                             ; across: p - q
        lda cars + R_PLATL,x
        sbc cars + R_PLATL,y
        sta mdl
        lda cars + R_PLATH,x
        sbc cars + R_PLATH,y
        sta mdl + 1
        bpl :+
        lda #0                          ; |p - q|
        sec
        sbc mdl
        sta mk
        lda #0
        sbc mdl + 1
        bne @nq
        lda mk
        jmp @cl
:       bne @nq
        lda mdl
@cl:    cmp #100
        bcs @nq
        jsr bump
@nq:    inc mbq
        jmp @q
@np:    inc mbp
        lda mbp
        cmp ncars
        bcs :+
        jmp @p
:       rts
; X, Y: the two records (X - Y across in mdl, along in mdz's sign: mdz + 1
; and the third byte were tested; mdz + 1's top bit set: X behind).
bump:   lda #12
        sta cars + R_HIT,x
        sta cars + R_HIT,y
        lda mdl + 1                     ; X right of Y: X +24, Y -24
        bmi @l
        jsr @push
        stx mk
        tya
        tax
        jsr @pull
        ldx mk
        jmp @slow
@l:     jsr @pull
        stx mk
        tya
        tax
        jsr @push
        ldx mk
@slow:  lda mdz + 1                     ; the one behind an eighth slower
        bmi :+
        tya
        tax
:       lda cars + R_SPDH,x
        lsr
        lsr
        lsr
        eor #$FF
        sec
        adc cars + R_SPDH,x
        sta cars + R_SPDH,x
        rts
@push:  clc
        lda cars + R_PLATL,x
        adc #24
        sta cars + R_PLATL,x
        bcc :+
        inc cars + R_PLATH,x
:       rts
@pull:  sec
        lda cars + R_PLATL,x
        sbc #24
        sta cars + R_PLATL,x
        bcs :+
        dec cars + R_PLATH,x
:       rts

; The line: a car past RACE_LAPS laps has its place; the race is over when
; all are in or 30 s after the first.
mp_finish:
        ldx #0
@c:     lda fin,x
        bne @n
        ldy car_ofs,x
        lda cars + R_POS2,y
        cmp #RACE_LAPS * 4
        bcc @n
        inc finc
        lda finc
        sta fin,x
        cpx lcar
        bne @n
        txa                             ; (mp_plx uses mk)
        pha
        jsr mp_ord                      ; nTH +n PTS (first: YOU WIN)
        pla
        tax
@n:     inx
        cpx ncars
        bne @c
        lda finc
        beq @r
        cmp ncars
        beq @over
        inc fint
        bne :+
        inc fint + 1
:       lda fint
        cmp #<(30 * TICK_HZ)
        lda fint + 1
        sbc #>(30 * TICK_HZ)
        bcc @r
@over:  lda state
        cmp #ST_PLAY
        bne @r
        lda #ST_OVER
        sta state
        lda #0
        sta state_t
        ldx lcar                        ; not over the line: the place it
        lda fin,x                       ; ended in, and its points
        bne @r
        jmp mp_ord
@r:     rts

; This machine's place and the points it gets (mp_pts) as the message:
; "  2ND   +4 PTS  ", first "YOU WIN  +7 PTS" (+10 as it stands).
mp_ord: jsr mp_place
        tax
        ldy #15
        cpx #1
        bne @pl
:       lda msg_win,y                   ; YOU WIN  +10 PTS
        sta msg_buf,y
        dey
        bpl :-
        lda #9                          ; (its points' 3 at 9)
        bne @m
@pl:    lda msg_fin,y                   ; nTH  +n PTS
        sta msg_buf,y
        dey
        bpl @pl
        txa
        ora #$30
        sta msg_buf + 2
        lda ord_a - 1,x
        sta msg_buf + 3
        lda ord_b - 1,x
        sta msg_buf + 4
        lda #7                          ; (at 7)
@m:     pha
        lda lcar
        jsr mp_pts
        tax
        pla
        tay
        txa
        cmp #10                         ; (10: as it stands)
        bcs @s
        ora #$30
        sta msg_buf + 2,y
        lda #$2B                        ; " +n"
        sta msg_buf + 1,y
        lda #$20
        sta msg_buf,y
@s:     lda #<msg_buf
        ldx #>msg_buf
        jmp message

; Car A's points: 1 for the race, and 3 for each car placed after it (1
; for a car the relay's bot drove); its place left in pqp.  The same on
; every machine: the places and mbt are.
mp_pts: sta pqc
        jsr mp_plx
        sta pqp
        lda #1
        sta pqs
        ldx ncars
@l:     dex
        bmi @o
        cpx pqc
        beq @l
        stx pqy
        txa
        jsr mp_plx
        ldx pqy
        cmp pqp
        beq @l                          ; (level: not beaten)
        bcc @l                          ; ahead of it
        lda #3
        ldy mbt,x
        beq :+
        lda #1
:       clc
        adc pqs
        sta pqs
        bne @l
@o:     lda pqs
        rts

; This machine's place, 1-ncars: 1 + the cars over the line before it, or
; (still racing) also those further on.  mp_plx: car A's.
mp_place:
        lda lcar
mp_plx: sta pcar
        lda #1
        sta mpl
        ldx pcar
        lda car_ofs,x
        sta mlo
        ldx #0
@q:     cpx pcar
        beq @n
        lda fin,x
        beq @race
        ldy pcar                        ; it is over the line: ahead unless
        lda fin,y                       ; I was first
        beq @ahead
        cmp fin,x
        bcs @ahead
        bcc @n
@race:  ldy pcar
        lda fin,y
        bne @n
        ldy car_ofs,x                   ; both racing: further on?
        stx mk
        ldx mlo
        lda cars + R_POS0,x
        cmp cars + R_POS0,y
        lda cars + R_POS1,x
        sbc cars + R_POS1,y
        lda cars + R_POS2,x
        sbc cars + R_POS2,y
        ldx mk
        bcs @n
@ahead: inc mpl
@n:     inx
        cpx ncars
        bne @q
        lda mpl
        rts

; The HUD in a race: the lap (for TIME's digits) and the place - 1 (for
; STAGE's).
.pushseg
.segment "XCODE"                        ; (at $7B00, as loaded)
; NAME on the main lines: fire, and the name (hello's, sent when joining)
; is typed.
name_go:
        lda t0
        and #JOY_FIRE
        beq @r
        lda #1
        sta nedit
        lda #$FF                        ; (a key down now: not new)
        sta kprev
        inc mdirty
        ldx #7                          ; (the name before: unchanged, no
:       lda hello + 6,x                 ; asking the relay again)
        sta nold,x
        dex
        bpl :-
@r:     rts

; Typing the name (menu_run, each step while nedit): A-Z, 0-9 and -, as
; the relay keeps names, 8 at most; DEL takes one back; RETURN, with one
; at least, ends it.
name_ed:
        inc mdirty                      ; (its cursor blinks)
        jsr key_get
        cmp kprev                       ; (a key newly down)
        beq @r
        sta kprev
        tax
        beq @r
        jsr name_len
        cpx #1
        beq @del
        cpx #2
        beq @ret
        cpy #8
        bcs @r
        txa
        sta hello + 6,y
@r:     rts
@del:   tya
        beq @r
        lda #0
        sta hello + 5,y
        rts
@ret:   tya
        beq @r
        jsr id_set                      ; the relay asked, VICX.ID written
        bcs @r                          ; (taken or bad: typing on)
        lda #0
        sta nedit
        lda stk                         ; (the stick: nothing new from typing)
        sta mprev
        rts
; Y = the name's length.
name_len:
        ldy #0
:       lda hello + 6,y
        beq :+
        iny
        cpy #8
        bne :-
:       rts

; The name on the NAME line (menu_draw), while typed a blinking < after it.
name_show:
        ldx nmsg_t                      ; (the relay's answer: TAKEN, BAD
        beq @nm                         ; NAME, GUEST, a while)
        ldx nmsg
        ldy #0
:       lda nmsg_s,x
        sta mtxt + 64 + 7,y
        inx
        iny
        cpy #8
        bne :-
        rts
@nm:    ldy #0
:       lda hello + 6,y
        beq :+
        and #$3F
        sta mtxt + 64 + 7,y
        iny
        cpy #8
        bne :-
:       lda nedit
        beq @r
        cpy #8
        bcs @r
        lda frame_c
        and #16
        beq @r
        lda #$3C                        ; <
        sta mtxt + 64 + 7,y
@r:     rts

; --- the player's name and token: VICX.ID, every VIC-X game's -------------
; VICX.ID, in the Ultimate's home folder: the name (8, ASCII, $00s after
; it) and the relay's token for it (8; $00s: a guest).  Read once at the
; start (id_load), written when a name is set (id_set); through the
; command interface's DOS target, as hello's name and token.
HELLO_NAME = hello + 6
HELLO_TOK  = hello + 18

; Command Y:X (length, then the bytes) to its end, waiting, at 1 MHz: the
; reply in rbuf (rlen), the status in sbuf.  Carry set: no interface, or
; no end in a while.
uci_do: lda UCI_CMD
        cmp #$C9
        bne @no
        stx t2
        sty t3
        jsr net_slow
        lda ns                          ; (a network command still going:
        beq @go                         ; its end first)
        jsr @wait
        lda #NS_IDLE
        sta ns
@go:    ldx t2
        ldy t3
        jsr uci_issue
        jsr @wait
        php
        jsr net_fast
        plp
        rts
@wait:  lda #16                         ; (up to some 25 s: a folder change
        sta uwait                       ; reads its whole listing, long on a
        ldx #0                          ; full card; given up early, every
        ldy #0                          ; reply after came one late)
:       jsr uci_ready
        bcs :+
        dex
        bne :-
        dey
        bne :-
        dec uwait
        bne :-
        sec                             ; (no end)
        rts
:       jsr uci_collect
        clc
        rts
@no:    sec
        rts
; Carry clear when the last status was 00 (OK).
uci_ok: lda sbuf
        cmp #'0'
        bne :+
        lda sbuf + 1
        cmp #'0'
        bne :+
        clc
        rts
:       sec
        rts

; VICX.ID into hello's name and token (the start: once, from menu_run).
id_load:
        lda UCI_CMD                     ; (the interface as it was left by
        cmp #$C9                        ; what ran before: aborted, its error
        bne @cl                         ; cleared, idle, as net_open does)
        jsr net_slow
        lda #C_ABORT | C_CLRERR
        sta UCI_CTRL
        ldx #0
        ldy #0
:       lda UCI_CTRL
        and #U_STATE
        beq :+
        dex
        bne :-
        dey
        bne :-
:       jsr net_fast
        jsr id_open
        lda #0
        sta rlen
        lda #<c_idr                     ; (its 16 bytes: judged by the length,
        ldy #>c_idr                     ; the status comes after the data)
        jsr id_cmd
        lda rlen
        cmp #16
        bcc @cl
        lda rbuf                        ; (a name, at least its first)
        beq @cl
        ldx #7
:       lda rbuf,x
        sta HELLO_NAME,x
        lda rbuf + 8,x
        sta HELLO_TOK,x
        dex
        bpl :-
        lda mk2                         ; (found in the home folder only: to
        cmp #3                          ; a drive's root now)
        bne @cl
        lda #<c_idc
        ldy #>c_idc
        jsr id_cmd
        jmp id_save
@cl:    lda #<c_idc
        ldy #>c_idc
        ; falls into id_cmd
; Command A:Y, carry as uci_do's and the status's.
id_cmd: tax
        jsr uci_do
        bcs :+
        jmp uci_ok
:       rts
; VICX.ID opened (A: $01 to read, $0A to write anew): at the root of /SD,
; else /Usb0, else /Usb1, else in the home folder: one place a machine
; whatever its settings (every VIC-X game the same order; the home folder,
; a setting, last: an older file found there moves to a root when saved).
; Carry set: none opened.
id_open:
        lda #$01
id_opn: sta c_ido + 3
        lda #<c_ido
        ldy #>c_ido
; The file of the open command A:Y opened, in those places in turn.
f_open: sta fopen
        sty fopen + 1
        lda #0
        sta mk2
@dir:   ldx mk2
        lda id_dl,x
        ldy id_dh,x
        jsr id_cmd
        bcs @next
        lda fopen
        ldy fopen + 1
        jsr id_cmd
        bcc @r
@next:  inc mk2
        lda mk2
        cmp #4
        bcc @dir
@r:     rts
id_dl:  .byte <c_sd, <c_usb, <c_usb1, <c_idh
id_dh:  .byte >c_sd, >c_usb, >c_usb1, >c_idh
c_sd:   .byte 5, 1, $11, "/SD"          ; DOS: change to /SD
c_usb:  .byte 7, 1, $11, "/Usb0"
c_usb1: .byte 7, 1, $11, "/Usb1"

; The name typed (RETURN): unchanged, kept; else the relay asked for it
; (REGISTER), its token kept (taken or bad: carry set, the answer shown,
; typing on); no relay: a guest's.  Then VICX.ID written.
id_set: ldx #7
:       lda HELLO_NAME,x
        cmp nold,x
        bne @new
        dex
        bpl :-
        ldx #7                          ; (unchanged and with its token: kept;
:       lda HELLO_TOK,x                 ; a guest's: asked again)
        bne @kept
        dex
        bpl :-
        bmi @new
@kept:  clc
        rts
@new:   ldx #7                          ; the old name's token: RENAME it
:       lda HELLO_TOK,x                 ; (its scores go with it), else
        bne @ren                        ; REGISTER the new one
        dex
        bpl :-
        lda #3 + 17                     ; (REGISTER, version 4: 17)
        bne @ask
@ren:   ldx #7
:       lda nold,x
        sta cbuf + 13,x
        lda HELLO_TOK,x
        sta cbuf + 21,x
        dex
        bpl :-
        lda #3 + 33                     ; (RENAME, version 4: 33)
@ask:   jsr id_reg
        cmp #1
        beq @bad
        cmp #2
        beq @bad
        cmp #3
        bne :+
        lda cbuf                        ; no relay: a registered name stays
        cmp #3 + 33                     ; until it can be renamed (typing on)
        beq @off
        lda #NM_GUEST                   ; (a guest's: a guest; asked next
        jsr nm_show                     ; time the name is set)
:       jsr id_save
        clc
        rts
@off:   lda #NM_NONET
        jsr nm_show
        sec
        rts
@bad:   ldx #NM_TAKEN
        cmp #1
        beq :+
        ldx #NM_BAD
:       txa
        jsr nm_show
        sec
        rts
nm_show:
        sta nmsg
        lda #100
        sta nmsg_t
        rts

; REGISTER (the name) to the relay until its KEY comes (2 s at most): A 0
; the name is this machine's (the token in hello), 1 taken, 2 bad, 3 no
; relay.  Waits; the menu still.
id_reg: sta cbuf                        ; A: 3 + the message's length
        lda #'N'                        ; REGISTER: N, the name (a rename:
        sta cbuf + 4                    ; then the old name and its token,
        ldx #7                          ; cbuf + 13 on, the caller's)
:       lda HELLO_NAME,x
        sta cbuf + 5,x
        dex
        bpl :-
        lda #'K'
        jsr relay_ask
        bcs @none
        lda rbuf + 3                    ; KEY: status, token (kept: the
        bne @st                         ; name's, only when it is ours)
        ldx #7
:       lda rbuf + 4,x
        sta HELLO_TOK,x
        dex
        bpl :-
        lda #0
        rts
@st:    cmp #1
        beq @r
        lda #2
@r:     rts
@none:  lda #3
        rts

; cbuf (its message from cbuf + 4, its length + 3 in cbuf) to the relay,
; again now and then, until a reply of type A comes (2 s at most): carry
; clear, the reply in rbuf; set: no relay.  Waits (the menu still).
relay_ask:
        sta rq_t
        lda handle_ok
        bne :+
        jsr net_slow
        jsr net_open
        php
        jsr net_fast
        plp
        bcs @none
:       lda #100
        sta rq_n
@send:  jsr ck_put                      ; (the cookie in, the header)
        ldx #<cbuf
        ldy #>cbuf
        jsr uci_do
        bcs @none
@read:  lda fcount                      ; (a frame between reads)
:       cmp fcount
        beq :-
        lda handle
        sta c_read + 3
        ldx #<c_read
        ldy #>c_read
        jsr uci_do
        bcs @none
        lda rlen
        cmp #4
        bcc @again
        lda rbuf + 1
        bne @again
        lda rbuf + 2
        cmp #'C'                        ; CHALLENGE: again, with its cookie
        bne :+                          ; (not a try)
        jsr ck_take
        jmp @send
:       cmp rq_t
        bne @again
        clc
        rts
@again: dec rq_n
        beq @none
        lda rq_n
        and #15                         ; (again, now and then)
        beq @send
        bne @read
@none:  sec
        rts
c_read: .byte 5, NET_T, N_READ, 0, 250, 0

; VICX.ID written: the name, the token.
id_save:
        lda #$0A                        ; (to write, anew)
        jsr id_opn
        bcs @cl
        lda #20
        sta cbuf
        lda #1
        sta cbuf + 1
        lda #$05                        ; WRITE_DATA: 2 bytes, then the data
        sta cbuf + 2
        lda #0
        sta cbuf + 3
        sta cbuf + 4
        ldx #7
:       lda HELLO_NAME,x
        sta cbuf + 5,x
        lda HELLO_TOK,x
        sta cbuf + 13,x
        dex
        bpl :-
        ldx #<cbuf
        ldy #>cbuf
        jsr uci_do
@cl:    lda #<c_idc
        ldy #>c_idc
        jmp id_cmd

; --- the relay: VICX.RLY, every VIC-X game's ------------------------------
; VICX.RLY, where VICX.ID is looked for: one line of ASCII text, the relay
; as host[:port] (arena.nebulasleuth.com:6465, 192.168.1.200), made on a
; PC; c_open's host and port then come from it. Read once at the start,
; after VICX.ID. A file that is missing, or not such a line (a host of
; 1-63 characters, a port of 1-65535), leaves the built-in relay.
RLY_MAX = 80                            ; the bytes read
rly_load:
        lda #<c_rlo
        ldy #>c_rlo
        jsr f_open
        bcs @cl
        lda #0
        sta rlen
        lda #<c_rlr                     ; (judged by its bytes, as VICX.ID)
        ldy #>c_rlr
        jsr id_cmd
        jsr rly_parse
@cl:    lda #<c_idc
        ldy #>c_idc
        jmp id_cmd

; rbuf (rlen bytes) as host[:port] into c_open, or nothing changed.
rly_parse:
        ldx #0
        lda rlen                        ; (a UTF-8 mark at the start: passed)
        cmp #3
        bcc @sp
        lda rbuf
        cmp #$EF
        bne @sp
        lda rbuf + 1
        cmp #$BB
        bne @sp
        lda rbuf + 2
        cmp #$BF
        bne @sp
        ldx #3
@sp:    cpx rlen                        ; spaces and tabs before it: passed
        bcs @b1
        lda rbuf,x
        cmp #' '
        beq :+
        cmp #9
        bne @host
:       inx
        bne @sp
@host:  stx rl_s
@hc:    cpx rlen                        ; the host: to ":", a space or a
        bcs @hend                       ; control character, or the end
        lda rbuf,x
        cmp #':'
        beq @hend
        cmp #'!'
        bcc @hend
        cmp #$7F
        bcs @b1
        inx
        bne @hc                         ; (always: rlen is at most RLY_MAX)
@b1:    rts
@hend:  txa
        sec
        sbc rl_s
        beq @b1
        cmp #RLY_HOST + 1
        bcs @b1
        sta rl_n
        lda #<RELAY_PORT                ; no port: the built-in one
        sta rl_p
        lda #>RELAY_PORT
        sta rl_p + 1
        cpx rlen
        bcs @nop
        lda rbuf,x
        cmp #':'
        beq @port
@nop:   jmp @ok
@port:  lda #0                          ; the port: digits, to a space or a
        sta rl_p                        ; control character, or the end
        sta rl_p + 1
        inx
        cpx rlen
        bcs @bad
        lda rbuf,x
        cmp #'!'
        bcc @bad
@pd:    cpx rlen
        bcs @pend
        lda rbuf,x
        cmp #'!'
        bcc @pend
        sec
        sbc #'0'
        cmp #10
        bcs @bad
        pha
        asl rl_p                        ; rl_p * 10 + the digit, to 65535
        rol rl_p + 1
        bcs @badp
        lda rl_p
        sta rl_q
        lda rl_p + 1
        sta rl_q + 1
        asl rl_p
        rol rl_p + 1
        bcs @badp
        asl rl_p
        rol rl_p + 1
        bcs @badp
        lda rl_p
        clc
        adc rl_q
        sta rl_p
        lda rl_p + 1
        adc rl_q + 1
        sta rl_p + 1
        bcs @badp
        pla
        clc
        adc rl_p
        sta rl_p
        bcc :+
        inc rl_p + 1
        beq @bad
:       inx
        bne @pd
@badp:  pla
@bad:   rts
@pend:  lda rl_p
        ora rl_p + 1
        beq @bad
@ok:    ldy #0                          ; into c_open
        ldx rl_s
:       lda rbuf,x
        sta c_host,y
        inx
        iny
        cpy rl_n
        bne :-
        lda #0
        sta c_host,y
        tya
        clc
        adc #5                          ; NET_T, N_UDP, the port, the 0
        sta c_open
        lda rl_p
        sta c_open + 3
        lda rl_p + 1
        sta c_open + 4
        rts

c_rlo:  .byte 11, 1, $02, $01, "VICX.RLY" ; open to read
c_rlr:  .byte 4, 1, $04, RLY_MAX, 0     ; read
c_idh:  .byte 2, 1, $17                 ; DOS: the home folder
c_ido:  .byte 10, 1, $02, $01, "VICX.ID" ; open (to read / to write anew)
c_idr:  .byte 4, 1, $04, 16, 0          ; read 16
c_idc:  .byte 2, 1, $03                 ; close
NM_TAKEN = 0
NM_BAD   = 8
NM_GUEST = 16
NM_NONET = 24
nmsg_s: SCR "TAKEN   BAD NAMEGUEST   NO RELAY"

; The key down now (the first in the matrix that is one of these): A-Z,
; 0-9, - as ASCII, 1 DEL, 2 RETURN; 0 none.  Uses A, X, Y, t2, t3.
key_get:
        ldy #7
@row:   lda kmask,y
        jsr krow
        beq @nx
        sta t2
        ldx #7
@col:   asl t2
        bcc @nc
        stx t3
        tya
        asl
        asl
        asl
        ora t3
        tax
        lda ktab,x
        bne @r
        ldx t3
@nc:    dex
        bpl @col
@nx:    dey
        bpl @row
        lda #0
@r:     rts
kmask:  .byte $FE, $FD, $FB, $F7, $EF, $DF, $BF, $7F
ktab:   .byte 1, 2, 0, 0, 0, 0, 0, 0                    ; DEL RETURN
        .byte "3WA4ZSE", 0
        .byte "5RD6CFTX"
        .byte "7YG8BHUV"
        .byte "9IJ0MKON"
        .byte 0, "PL-", 0, 0, 0, 0
        .byte 0, 0, 0, 0, 0, 0, 0, 0
        .byte "1", 0, 0, "2", 0, 0, "Q", 0

.segment "MPCODE"                       ; (XCODE is full)
; --- MULTIPLAYER's lines, the lobby, the high scores -------------------------
; menu_run for mopt 2 (the lobby), 3 (MULTIPLAYER: JOIN RACE, HIGH SCORES,
; BACK), 4 (the high scores); A mopt, t0 what is newly pressed.  RUN/STOP
; (or left) leaves each: the lobby (its join aborted) and the scores back
; to MULTIPLAYER's lines, those to the main ones.
mp_menu:
        sta mk2
        lda #$7F                        ; RUN/STOP: as left
        jsr krow
        and #$80
        beq :+
        lda #JOY_LEFT
        ora t0
        sta t0
:       lda mk2
        cmp #3
        beq @sub
        bcs @hs
        lda t0                          ; the lobby: fire or left leaves it
        and #JOY_FIRE | JOY_LEFT
        beq @r
        jmp net_quit
@sub:   lda t0
        and #JOY_LEFT
        bne @main
        lda t0
        and #JOY_FIRE
        beq @r
        lda msel
        bne :+
        jmp net_join                    ; JOIN RACE
:       cmp #1
        bne @main
        jmp hs_enter                    ; HIGH SCORES
@main:  lda #0                          ; BACK: the main lines, on MULTIPLAYER
        sta mopt
        lda #1
        sta msel
        inc mdirty
@r:     rts
@hs:    lda t0                          ; the scores: up and down scroll them
        and #JOY_FIRE | JOY_LEFT
        bne @back
        lda t0
        and #JOY_UP
        beq :+
        lda hs_top
        beq @r
        dec hs_top
        jmp hs_draw
:       lda t0
        and #JOY_DOWN
        beq @r
        lda hs_top
        clc
        adc #4
        cmp hs_n
        bcs @r
        inc hs_top
        jmp hs_draw
@back:  lda #3                          ; MULTIPLAYER's lines, on HIGH SCORES
        sta mopt
        lda #1
        sta msel
        inc mdirty
        rts

; MULTIPLAYER on the main lines (fire): its own lines.
mp_sub: lda #3
        sta mopt
        lda #0
        sta msel
        inc mdirty
        rts

; menu_draw's lines for mopt A (1-4) into mtxt: carry clear, they take the
; cursor (the options', MULTIPLAYER's); set, as they are (mlob: the lobby's,
; the scores').
mp_tpl: ldx #79
        cmp #1
        beq @o
        cmp #3
        beq @m
:       lda mlob,x
        sta mtxt,x
        dex
        bpl :-
        sec
        rts
@o:     lda mtpl2,x
        sta mtxt,x
        dex
        bpl @o
        clc
        rts
@m:     lda mtpl3,x
        sta mtxt,x
        dex
        bpl @m
        clc
        rts
mtpl3:  SCR " JOIN RACE      "
        SCR " HIGH SCORES    "
        SCR " BACK           "
        SCR "                "
        SCR "                "

.if TIMING                              ; (test builds timing the road, alone:
hs_enter:                               ; their MPCODE is full)
hs_draw:
        rts
.else
; HIGH SCORES: the relay's first page (10 players at most, QUERY: this
; game, page 0, this name) on the panel, 4 at a time; no relay: said so.
hs_enter:
        lda #4
        sta mopt
        lda #0
        sta hs_top
        sta hs_n
        lda #'Q'                        ; QUERY: Q, GAME, page, NAME
        sta cbuf + 4
        ldx #3
:       lda hello + 2,x
        sta cbuf + 5,x
        dex
        bpl :-
        lda #0
        sta cbuf + 9
        ldx #7
:       lda HELLO_NAME,x
        sta cbuf + 10,x
        dex
        bpl :-
        lda #3 + 22                     ; (version 4: 22, the COOKIE last)
        sta cbuf
        lda #'P'
        jsr relay_ask
        lda #$FF                        ; (no relay: hs_n $FF)
        bcs :+
        lda rbuf + 6                    ; PAGE: page, ranked (2), rows
:       sta hs_n
        ; falls into hs_draw
; The scores' lines into mlob: a heading, then 4 players from hs_top
; (rank, name, wins; this machine's name marked >).
hs_draw:
        inc mdirty
        ldx #79
        lda #$20
:       sta mlob,x
        dex
        bpl :-
        ldx #15
:       lda hs_hdr,x
        sta mlob,x
        dex
        bpl :-
        ldy #0                          ; (none, or no relay: said so)
        lda hs_n
        beq :+
        cmp #$FF
        bne @rows
        ldy #16
:       ldx #0
:       lda hs_say,y
        sta mlob + 32,x
        iny
        inx
        cpx #16
        bne :-
        rts
@rows:  lda #0
        sta hs_l
@ln:    lda hs_top
        clc
        adc hs_l
        cmp hs_n
        bcc :+
        rts
:       sta t0                          ; its row: rbuf + 7 + index * 18
        asl
        sta t1
        asl
        asl
        asl
        adc t1
        adc #7
        tay
        ldx #0
:       lda rbuf,y
        sta hrow,x
        iny
        inx
        cpx #18
        bne :-
        lda hs_l                        ; its line: (hs_l + 1) * 16
        clc
        adc #1
        asl
        asl
        asl
        asl
        sta t2
        tax
        lda hrow                        ; the rank (at most 99 shown)
        ldy hrow + 1
        beq :+
        lda #99
:       jsr hs_2
        jsr hs_pts                      ; the points
        ldx t2
        ldy #0                          ; the name; this machine's: >
        sty t0
:       lda hrow + 2,y
        cmp HELLO_NAME,y
        beq :+
        inc t0
:       and #$3F
        bne :+
        lda #$20
:       sta mlob + 3,x
        inx
        iny
        cpy #8
        bne :---
        lda t0
        bne :+
        ldx t2
        lda #$3E                        ; >
        sta mlob + 2,x
:       inc hs_l
        lda hs_l
        cmp #4
        bcs @end
        jmp @ln
@end:   rts
; A (at most 99 shown) as two digits at mlob + X, a leading 0 a space.
; Keeps X.
hs_2:   cmp #100
        bcc :+
        lda #99
:       stx t1
        jsr two
        pha
        txa
        ldx t1
        cmp #$30
        bne :+
        lda #$20
:       sta mlob,x
        pla
        sta mlob + 1,x
        rts
; The points (hrow + 12, at most 9999 shown) as four digits at mlob + t2 +
; 12, leading 0s spaces.
hs_pts: lda hrow + 12
        sta t0
        lda hrow + 13
        sta t1
        cmp #>10000
        bcc :+
        bne @big
        lda t0
        cmp #<10000
        bcc :+
@big:   lda #<9999
        sta t0
        lda #>9999
        sta t1
:       lda t2
        clc
        adc #12
        tax
        ldy #0                          ; (a digit seen: 0s shown)
        sty hs_z
@dg:    lda #$30
        sta mlob,x
@sub:   lda t0
        sec
        sbc hs_dlo,y
        pha
        lda t1
        sbc hs_dhi,y
        bcc @put
        sta t1
        pla
        sta t0
        inc mlob,x
        bne @sub
@put:   pla
        lda mlob,x
        cmp #$30
        bne :+
        lda hs_z
        bne @nx
        cpy #3
        beq @nx
        lda #$20
        sta mlob,x
        bne @nx2
:       sta hs_z
@nx:
@nx2:   inx
        iny
        cpy #4
        bne @dg
        rts
hs_dlo: .byte <1000, <100, <10, <1
hs_dhi: .byte >1000, >100, >10, >1
hs_hdr: SCR "   NAME      PTS"
hs_say: SCR "  NO RACES YET  "
        SCR "    NO RELAY    "
.endif
.popseg

; A race's HUD (hud, each step): LAP n/N, POS n, and after it (text sprite
; 6, moved there: nos_hud) the gap in metres (about z / 41): + to the car
; behind when first, - to the car ahead.  Over the line: no gap, the
; FINISHED message held up until the race ends.
mp_hud: jsr hud_tv
        ora #$30
        sta HUDTXT + 4
        lda #$2F                        ; /
        sta HUDTXT + 5
        lda #$30 + RACE_LAPS
        sta HUDTXT + 6
        ldx #3
:       lda txt_lap,x
        sta HUDTXT,x
        lda txt_pos,x
        sta HUDTXT + 8,x
        dex
        bpl :-
        jsr mp_place
        sta mk3
        ora #$30
        sta HUDTXT + 12
        lda #$20
        sta HUDTXT + 7
        sta HUDTXT + 13
        sta HUDTXT + 14
        sta HUDTXT + 15
        ldx #7
:       sta HUDTXT + 48,x
        dex
        bpl :-
        ldx lcar
        lda fin,x
        beq @gap
        lda msg_t                       ; over the line: the message held
        cmp #50
        bcs :+
        lda #50
        sta msg_t
:       ldx lcar                        ; (first: the flags)
        lda fin,x
        cmp #1
        bne :+
        jmp mp_flags
:       rts
@gap:   ldy car_ofs,x
        lda cars + R_POS0,y
        sta mpz
        lda cars + R_POS1,y
        sta mpz + 1
        lda cars + R_POS2,y
        sta mpz + 2
        lda #$FF
        sta gap
        sta gap + 1
        sta gap + 2
        ldx #0
@c:     cpx lcar
        beq @n
        ldy car_ofs,x
        lda mk3
        cmp #1
        bne @ah
        sec                             ; first: me - it
        lda mpz
        sbc cars + R_POS0,y
        sta t0
        lda mpz + 1
        sbc cars + R_POS1,y
        sta t1
        lda mpz + 2
        sbc cars + R_POS2,y
        jmp @cmp
@ah:    sec                             ; else: it - me
        lda cars + R_POS0,y
        sbc mpz
        sta t0
        lda cars + R_POS1,y
        sbc mpz + 1
        sta t1
        lda cars + R_POS2,y
        sbc mpz + 2
@cmp:   bmi @n                          ; (the other way: not this one)
        sta t2
        lda t0                          ; nearer than the nearest yet?
        cmp gap
        lda t1
        sbc gap + 1
        lda t2
        sbc gap + 2
        bcs @n
        lda t0
        sta gap
        lda t1
        sta gap + 1
        lda t2
        sta gap + 2
@n:     inx
        cpx ncars
        bne @c
        lda gap + 2
        cmp #$FF
        bne :+
        rts                             ; (none)
:       ldy #5                          ; m = z / 32 * (1 - 1/4 + 1/32)
:       lsr gap + 2
        ror gap + 1
        ror gap
        dey
        bne :-
        lda gap
        sta t0
        lda gap + 1
        sta t1
        lsr gap + 1
        ror gap
        lsr gap + 1
        ror gap
        sec
        lda t0
        sbc gap
        sta t0
        lda t1
        sbc gap + 1
        sta t1
        ldy #3
:       lsr gap + 1
        ror gap
        dey
        bne :-
        clc
        lda t0
        adc gap
        sta t0
        lda t1
        adc gap + 1
        sta t1
        lda t0                          ; at most 9999
        cmp #<10000
        lda t1
        sbc #>10000
        bcc :+
        lda #<9999
        sta t0
        lda #>9999
        sta t1
:       lda #$2B                        ; + or -
        ldy mk3
        cpy #1
        beq :+
        lda #$2D
:       sta HUDTXT + 48
        ldy #1                          ; the digits, no leading zeros
        lda #0
        sta mk2
        ldx #3
@d:     lda #0
        sta mk
@s:     sec
        lda t0
        sbc p10_l,x
        sta t2
        lda t1
        sbc p10_h,x
        bcc @put
        sta t1
        lda t2
        sta t0
        inc mk
        bne @s
@put:   lda mk
        ora mk2
        bne :+
        txa
        bne @nd
:       lda mk
        ora #$30
        sta HUDTXT + 48,y
        iny
        sta mk2
@nd:    dex
        bpl @d
        lda #$0D                        ; M
        sta HUDTXT + 48,y
@r:     rts
p10_l:  .byte <1, <10, <100, <1000
p10_h:  .byte >1, >10, >100, >1000

; A race's weather (mp_new, after the dice): each stage's, by its chance
; as a game alone's (weather_set), all at once from the race's dice, so
; the same on every machine; then this machine's stage's shown.  The
; grip is each car's own stage's (mp_tick).
mp_wx:  ldx #3
@s:     stx mk
        lda #0
        sta rwl,x
        lda wx_stage,x
        beq @put
        jsr rand
        ldx mk
        cmp wx_chance,x
        bcs @dry
        jsr rand                        ; light, medium or heavy (0-2)
        ldx mk
        and #3
        cmp #3
        bne :+
        lda #1
:       sta rwl,x
        lda wx_stage,x
        bne @put
@dry:   lda #0
@put:   sta rwk,x
        dex
        bpl @s
        ; falls into mp_wx_show
; This machine's car's stage's weather on the screen (wkind, wlevel: the
; drops, the road's colours).
mp_wx_show:
        ldx stage
        lda rwl,x
        sta wlevel
        lda rwk,x
        sta wkind
        bne :+
        jmp wx_road
:       jmp wx_load

; The winner's checkered flags beside the message, waving (FLAGS_V, two
; frames, 8 steps each): drop entries 0 and 1 (weather_spr set them
; earlier this step: two drops fewer in the rain).
mp_flags:
        lda #0
        sta ptr
        ldy spt + 1
        iny
        sty ptr + 1
        lda frame_c                     ; the frame: frame_c / 8 & 1, 16
        and #8                          ; patterns (512 bytes) each
        asl
        sta t0
        ldx #15
        ldy #(S_DROP - 32) * 8 + 15
:       lda flag_e,x
        cpx #4                          ; (the pattern's low byte: + frame)
        beq @p
        cpx #12
        bne @s
@p:     clc
        adc t0
@s:     sta (ptr),y
        dey
        dex
        bpl :-
        rts
FLAG_Y = 58                             ; (the message: x 64-319, y 70)
FLAG_L = 64 - 6 - 32                    ; 6 pixels clear of it each side
FLAG_R = 320 + 6
flag_e: .byte <FLAG_L, (>FLAG_L & 3) | VICX_SW_32 | VICX_SH_32, FLAG_Y, VICX_S_ON
        .word P_FLAGS
        .byte 7, 0
        .byte <FLAG_R, (>FLAG_R & 3) | VICX_SW_32 | VICX_SH_32 | VICX_S_FLIPX, FLAG_Y, VICX_S_ON
        .word P_FLAGS
        .byte 7, 0
.assert <P_FLAGS + 16 < 256, error, "the flags' patterns: low byte + frame"

hud_tv: lda mp
        bne :+
        lda tsec
        rts
:       lda pos2
        lsr
        lsr
        clc
        adc #1
        cmp #RACE_LAPS + 1
        bcc :+
        lda #RACE_LAPS
:       rts
hud_sv: lda mp
        bne :+
        lda stage
        rts
:       jsr mp_place
        sec
        sbc #1
        rts

; Each step (objects, for ghost_upd): the other cars in the last objects,
; in their colours.
mp_draw:
        lda #NOBJ - 1
        sta mslot
        ldx #0
@q:     cpx lcar
        bne :+
        jmp @n
:       stx mk
        ldy car_ofs,x
        lda pbank,x
        ldx mslot
        sta o_bank,x
        clc                             ; its car: 410 on from its camera
        lda cars + R_POS0,y
        adc #<410
        sta o_z0,x
        lda cars + R_POS1,y
        adc #>410
        sta o_z1,x
        lda cars + R_POS2,y
        adc #0
        sta o_z2,x
        lda cars + R_PLATL,y
        sta o_latl,x
        lda cars + R_PLATH,y
        sta o_lath,x
        lda #1
        sta o_act,x
        lda #0
        sta o_flip,x
        sta o_zf,x
        lda cars + R_SPIN,y             ; its view: in a spin the car turned
        sta mk2                         ; (as car_sprite: spin_k by the
        lda cars + R_CRASH,y            ; crash's count, the other way
.ifdef RACER_PSPIN
        lda #RACER_PSPIN                ; (test: the others at this count)
.endif
        beq @st                         ; 16 - k; 9-15 are 7-1 mirrored)
        tay
        lda spin_k,y
        ldy mk2
        beq :+
        eor #$FF
        clc
        adc #17
        and #15
:       tay
        beq @st
        cpy #9
        bcc :+
        eor #$FF
        clc
        adc #17
        tay
        lda #VICX_S_FLIPX
        sta o_flip,x
:       tya
        clc
        adc #OT_PSPIN - 1
        bne @k
@st:    lda #OT_PCAR
@k:     sta o_kind,x
        dec mslot
        ldx mk
@n:     inx
        cpx ncars
        beq :+
        jmp @q
:       rts

; A race of A cars (2-4), this machine's car X, the dice from seed: every
; car on the line side by side, the last objects theirs.
mp_new: sta ncars
        stx lcar
        lda #ST_PLAY
        sta state
        lda #0
        sta sstage
        sta panel_ok
        sta minfo
        jsr reset_run
        jsr song_set
        jsr shd_load                    ; (the font's glyphs 33-40 until then)
        XRAM_TO_VRAM FLAGS, FLAGS_V, FLAGS_LEN      ; (the winner's flags)
        jsr mp_wx                       ; the race's weather
        lda #0
        jsr layout
        ldx #4                          ; LAP and POS on the HUD
:       lda txt_lap,x
        sta txt_time,x
        dex
        bpl :-
        ldx #5
:       lda txt_pos,x
        sta txt_stage,x
        dex
        bpl :-
        lda #NOS_N0                     ; every car as it starts
        sta nos_n
        lda #0
        sta nos_t
        sta tap_t
        sta air
        sta lift
        sta lift + 1
        sta vz
        sta vz + 1
        sta land_t
        sta cp_n
        sta stv
        sta finc
        sta fint
        sta fint + 1
        sta gt
        sta gt + 1
        lda #JOY_FIRE
        sta f_was
        lda #99
        sta tsec
        lda pos1                        ; (the grid's rows from here)
        sta mk2
        ldx #0
@c:     lda grid_l,x
        sta platl
        lda grid_h,x
        sta plath
        clc
        lda mk2
        adc grid_z,x
        sta pos1
        lda #0
        sta fin,x
        stx mk
        jsr swap_out
        ldx mk
        inx
        cpx ncars
        bne @c
        lda #NOBJ + 1                   ; the other cars: the last objects
        sec
        sbc ncars
        sta onmax
        tax
:       lda #0
        sta o_act,x
        sta o_vis,x
        lda #$FF
        sta o_size,x
        inx
        cpx #NOBJ
        bcc :-
        ldx lcar
        lda pbank,x
        sta cbank
        lda #1
        sta mp
        ldx lcar
        jsr swap_in
        lda #<msg_go
        ldx #>msg_go
        jmp message

; Out of a race (a game alone, the demo; a network race left): the HUD's
; words, the car's colour.
mp_off: lda #0
        sta mp
        sta nst
        lda #7
        sta cbank
        ldx #4
:       lda txt_time0,x
        sta txt_time,x
        dex
        bpl :-
        ldx #5
:       lda txt_stage0,x
        sta txt_stage,x
        dex
        bpl :-
        ; falls into shd_load: the demo behind the menu jumps too
; The car's shadow into the HUD font's glyphs 33-40 (the font is built
; there at the start), before the demo, a game (both: mp_off) or a race.
shd_load:
        XRAM_TO_VRAM SHADOW, SHADOW_V, SHADOW_LEN
        rts


; --- the network: a race through the relay -------------------------------------------
; The arena's relay (arena/relay.py; protocol version 4, game RACR):
; MULTIPLAYER on the menu opens a UDP socket to it through the Ultimate's
; command interface (UCI, network target), says HELLO, and shows the lobby
; on the panel (WAITING or STARTING IN n, the names).  START gives the
; seed, the players and this machine's slot: a race of those cars
; (mp_new), run by the relay's STEPS (every player's stick, 25 a second):
; a step is two ticks (net_ticks), played as the clock allows with
; `delay' held back against jitter.  An INPUT (the stick, and a checksum
; after every 25th step) every second frame, a READ otherwise: one command
; at a time, left running while the game draws (a READ with nothing there
; takes 40 ms).  The race over: RESULT (the places) until END, then the
; menu.  Ported from the arena (demos/arena_core.inc on claude/arena).
U_BUSY  = $01
U_DACC  = $02
U_ERR   = $08
U_STATE = $30
U_STATAV = $40
U_DATAAV = $80
C_PUSH  = $01
C_DACC  = $02
C_ABORT = $04
C_CLRERR = $08
NET_T   = $03
N_UDP   = $08
N_READ  = $10
N_WRITE = $11
NS_IDLE = 0
NS_WRITE = 1
NS_READ = 2
RING    = 64                    ; steps held ahead
NET_LOBBY = 1                   ; nst: 0 none
NET_RACE = 2

; MULTIPLAYER (fire on the menu): the socket if there is none, then the
; lobby on the panel (HELLO at once); without a network the reason there.
; Until the relay answers the panel says what is going on: the relay's
; address under the first line; CONNECTING (drawn at once: the open
; waits, a host's name looked up), and the try (2, 3); JOINING RELAY;
; NO REPLY and the seconds when the relay has said nothing for NOREPLY_S
; (net_wait).  An open that failed: the Ultimate's status on the last
; line.
NOREPLY_S = 5
net_join:
        ldx #15                         ; (RELAY LOST: gone)
        lda #$20
:       sta mtpl3 + 64,x
        dex
        bpl :-
        lda #2                          ; the lobby's lines on the panel
        sta mopt
        jsr lob_clear                   ; (no names yet)
        jsr lob_relay
        lda #0
        sta nwf
        sta nws
        lda handle_ok
        bne @hello
        lda #<m_conn
        ldx #>m_conn
        jsr lob_line0
        jsr net_slow
        jsr net_open
        php
        jsr net_fast
        plp
        bcc @hello
        rts
@hello: lda #NET_LOBBY
        sta nst
        lda #25                         ; (a HELLO at once)
        sta nfs
        lda #<m_join
        ldx #>m_join
        jmp lob_line0

; The socket to the relay (waits; at the join only).  Carry set, and the
; reason on the lobby's first line, when there is none.
net_open:
        lda UCI_CMD
        cmp #$C9
        beq :+
        lda #<m_nouci
        ldx #>m_nouci
        jmp @fail
:       lda #C_ABORT | C_CLRERR
        sta UCI_CTRL
        ldx #0                          ; idle (a while at most)
        ldy #0
:       lda UCI_CTRL
        and #U_STATE
        beq :+
        dex
        bne :-
        dey
        bne :-
:       ldx #<c_ident                   ; IDENTIFY first (the arena found the
        ldy #>c_ident                   ; first command after UCI is switched
        jsr uci_issue                   ; on can fail)
:       jsr uci_ready
        bcc :-
        jsr uci_collect
        lda #3                          ; open: three tries
        sta mk2
@open:  lda #4                          ; (the try on the panel, now: a
        sec                             ; name's lookup can take seconds)
        sbc mk2
        cmp #2
        bcc :+
        ora #$30
        sta mlob + 12
        inc mdirty
:       jsr menu_draw
        ldx #<c_open
        ldy #>c_open
        jsr uci_issue
:       jsr uci_ready
        bcc :-
        jsr uci_collect
        lda sbuf
        cmp #'0'
        bne @retry
        lda sbuf + 1
        cmp #'0'
        beq @ok
@retry: dec mk2
        beq @nonet
        lda #C_ABORT | C_CLRERR
        sta UCI_CTRL
:       lda UCI_CTRL
        and #U_STATE
        bne :-
        beq @open
@ok:    lda rbuf
        sta handle
        lda #1
        sta handle_ok
        lda #NS_IDLE
        sta ns
        clc
        rts
@nonet: ldx #<sbuf                      ; (the Ultimate's why: the last line)
        ldy #>sbuf
        jsr lob_stat
        lda #<m_nonet
        ldx #>m_nonet
@fail:  jsr lob_line0
        sec
        rts

.pushseg
.segment "XCODE"                        ; (MPCODE is full)
; The lobby's lines 1-4 cleared.
lob_clear:
        ldx #63
        lda #$20
:       sta mlob + 16,x
        dex
        bpl :-
        inc mdirty
        rts

m_conn:    SCR " CONNECTING     "      ; (the try at 12)
m_norep:   SCR " NO REPLY   00S "      ; (the seconds at 12)

; A status of the Ultimate's at Y:X (ASCII, ended by 0: sbuf, wst) on the
; lobby's last line, as much as fits.
lob_stat:
        stx pp
        sty pp + 1
        ldy #0
:       lda (pp),y
        beq :+
        jsr sc_of
        sta mlob + 64,y
        iny
        cpy #16
        bne :-
:       inc mdirty
        rts

; The relay's address on lines 1-3, as much as fits: its host (c_host),
; ":" and the port (c_open's).
lob_relay:
        lda #0
        sta mk2                         ; (the place on the lines)
        tay
:       lda c_host,y
        beq :+
        jsr sc_of
        jsr lr_put
        iny
        cpy #RLY_HOST
        bne :-
:       lda #':'
        jsr lr_put
        lda c_open + 3
        sta pw
        lda c_open + 4
        sta pw + 1
        ldy #0                          ; five digits, from 10000s
        sty pz
@dg:    ldx #0
@sub:   lda pw
        sec
        sbc pdec_l,y
        sta pt
        lda pw + 1
        sbc pdec_h,y
        bcc @put
        sta pw + 1
        lda pt
        sta pw
        inx
        bne @sub
@put:   txa                             ; (a 0 before the first other digit:
        ora pz                          ; left out, but for the ones)
        bne :+
        cpy #4
        bne @nx
:       inc pz
        txa
        ora #$30
        jsr lr_put
@nx:    iny
        cpy #5
        bne @dg
        inc mdirty
        rts
lr_put: ldx mk2                         ; A at the next place (to 48), keeps Y
        cpx #48
        bcs :+
        sta mlob + 16,x
        inc mk2
:       rts
pdec_l:  .byte <10000, <1000, <100, <10, <1
pdec_h:  .byte >10000, >1000, >100, >10, >1
.popseg

; The lobby's first line from the text at A/X (16 screen codes).
lob_line0:
        sta pp
        stx pp + 1
        ldy #15
:       lda (pp),y
        sta mlob,y
        dey
        bpl :-
        inc mdirty
        rts

; Out of the lobby or the race (the socket stays; the relay lets a silent
; player go after 3 s): the menu.
net_quit:
        lda #0
        sta nst
        sta msel
        lda #3                          ; (MULTIPLAYER's lines)
        sta mopt
        inc mdirty
        rts

; Each step (ticks) while there is a lobby or a race: the command in
; flight collected, the next one started.  At 1 MHz: the command interface
; does not keep up with the Ultimate's turbo (in turbo the socket did not
; open: no status came back), so the CPU slows for it (net_slow, net_fast).
net_poll:
        jsr net_slow
        jsr net_poll2
        jsr net_fast
        lda nread                       ; the reply, at full speed
        beq :+
        lda #0
        sta nread
        jsr on_read
:       lda nst                         ; the lobby or a race: the relay's
        beq :+                          ; silence
        jsr net_wait
:       lda nsgo                        ; START came: the race, at full speed
        beq :+
        lda #0
        sta nsgo
        lda nsa
        ldx nsx
        jsr mp_new
        lda #NET_RACE
        sta nst
        lda #2                          ; (an INPUT at once)
        sta nfs
:       rts
net_slow:
        lda tmode
        beq @r
        cmp #2
        beq @d
        lda tspeed
        and #$F0
        sta $D031
        rts
@d:     lda #0
        sta $D030
@r:     rts
net_fast:
        lda tmode
        beq :+
        jmp turbo_set
:       rts
net_poll2:
        lda nfs                         ; frames since the last send
        clc
        adc dt
        bcc :+
        lda #255
:       sta nfs
        lda ns
        beq @issue
        jsr uci_ready
        bcs :+
        rts
:       jsr uci_collect
        lda ns
        cmp #NS_READ
        bne @wr
        inc nread                       ; (handled after net_fast: at 1 MHz a
        bne :+                          ; LOBBY took 100 lines, into the road)
@wr:    ldx #15                         ; (a WRITE: its status kept, wst)
@ws:    lda sbuf,x
        sta wst,x
        dex
        bpl @ws
:       lda #NS_IDLE
        sta ns
@issue: lda nst
        bne :+
        rts
:       cmp #NET_RACE
        beq @race
        lda nfs                         ; the lobby: HELLO twice a second
        cmp #25
        bcc @read
        jmp send_hello
@race:  lda nfs                         ; a race: INPUT every second frame
        cmp #2
        bcc @read
        lda state                       ; (over: RESULT and INPUT in turn)
        cmp #ST_OVER
        bne :+
        lda rtog
        eor #1
        sta rtog
        beq :+
        jmp send_result
:       jmp send_input
@read:  lda #NET_T
        sta cbuf + 1
        lda #N_READ
        sta cbuf + 2
        lda handle
        sta cbuf + 3
        lda #250
        sta cbuf + 4
        lda #0
        sta cbuf + 5
        lda #5
        sta cbuf
        lda #NS_READ
        sta ns
        ldx #<cbuf
        ldy #>cbuf
        jmp uci_issue

; The protocol's version 4 address check (relay docs/relay.md 6.13): a
; CHALLENGE's cookie (rbuf + 3 on) kept, for the end of every HELLO,
; REGISTER, RENAME and QUERY.  Uses X.
ck_take:
        ldx #7
:       lda rbuf + 3,x
        sta hello_ck,x
        dex
        bpl :-
        rts
; cbuf for relay_ask: the cookie as its message's last 8 bytes (to cbuf +
; cbuf), and the WRITE's header.  Uses A, X, Y.
ck_put: ldy cbuf
        ldx #7
:       lda hello_ck,x
        sta cbuf,y
        dey
        dex
        bpl :-
ck_hdr: lda #NET_T                      ; (send_cbuf's too)
        sta cbuf + 1
        lda #N_WRITE
        sta cbuf + 2
        lda handle
        sta cbuf + 3
        rts

send_hello:
        ldx #HELLO_LEN - 1
:       lda hello,x
        sta cbuf + 4,x
        dex
        bpl :-
        lda #3 + HELLO_LEN
        jmp send_cbuf

; INPUT: the next step wanted (2), the stick (N: bit 5), the checksum's step (2), the checksum (2)
send_input:
        lda #'I'
        sta cbuf + 4
        lda held
        sta cbuf + 5
        lda held + 1
        sta cbuf + 6
        lda #$EF                        ; N: nitro
        jsr krow
        and #$80
        beq :+
        lda #JOY_NOS
:       ora njoy                        ; (the stick last step: sticks, or a
        sta cbuf + 7                    ; test's autopilot)
        ldx #3
:       lda sum_step,x
        sta cbuf + 8,x
        dex
        bpl :-
        lda #3 + 8
        jmp send_cbuf

; RESULT: the step it ended at (2), the winner's slot, the points (4:
; mp_pts', by place, those still racing placed by distance, the HUD's POS)
; and the podiums (4: 1 for the first three).
send_result:
        lda #'F'
        sta cbuf + 4
        lda played
        sta cbuf + 5
        lda played + 1
        sta cbuf + 6
        lda #$FF                        ; the winner: first over the line
        sta cbuf + 7
        ldx #MAXCAR - 1
@p:     lda #0
        sta cbuf + 12,x
        sta cbuf + 8,x
        cpx ncars
        bcs @nx
        lda fin,x
        cmp #1
        bne :+
        stx cbuf + 7
:       stx rsx
        txa
        jsr mp_pts
        ldx rsx
        sta cbuf + 8,x
        ldy pqp
        cpy #4
        bcs @nx
        lda #1
        sta cbuf + 12,x
@nx:    dex
        bpl @p
        lda #3 + 12
        jmp send_cbuf

send_cbuf:                              ; WRITE_SOCKET of cbuf + 4 on; A: the command's length
        sta cbuf
        jsr ck_hdr
        lda #0
        sta nfs
        lda #NS_WRITE
        sta ns
        ldx #<cbuf
        ldy #>cbuf
        jmp uci_issue

; A datagram from the relay (rbuf: its length (2), then it).
on_read:
        lda rlen
        cmp #3
        bcc @out
        lda rbuf + 1
        bne @out                        ; ($FFFF: nothing came)
        ldx #0                          ; (the relay spoke: net_wait's 0)
        stx nwf
        stx nws
        lda rbuf + 2
        ldx nst
        cpx #NET_RACE
        beq @race
        cmp #'L'
        bne :+
        jmp on_lobby
:       cmp #'S'
        bne :+
        jmp on_start
:       cmp #'C'                        ; CHALLENGE (the address check): its
        bne :+                          ; cookie, and the HELLO again at once
        jsr ck_take
        lda #25
        sta nfs
        rts
:       cmp #'R'
        bne @out
        lda #0                          ; refused: why, on the panel
        sta nst
        lda #<m_refused
        ldx #>m_refused
        ldy rbuf + 3
        cpy #5
        bne :+
        lda #<m_taken
        ldx #>m_taken
:       jmp lob_line0
@race:  cmp #'T'
        bne :+
        jmp on_steps
:       cmp #'E'
        bne :+
        jsr net_quit                    ; END: the menu
        jmp new_demo
:       cmp #'D'
        bne @out
        lda #<m_desync
        ldx #>m_desync
        jmp message
@out:   rts

; LOBBY: GROUP (4), state, seconds, players (mask), NAMES (4 x 8)
on_lobby:
        jsr lob_clear                   ; (the address, a status: gone)
        lda rbuf + 7
        bne :+
        lda #<m_wait
        ldx #>m_wait
        jsr lob_line0
        jmp @names
:       lda #<m_count
        ldx #>m_count
        jsr lob_line0
        lda rbuf + 8
        jsr two
        stx mlob + 13
        sta mlob + 14
@names: ldx #0                          ; the four names, a line each
@n:     stx mslot
        txa                             ; the name: rbuf + 10 + 8 x
        asl
        asl
        asl
        clc
        adc #10
        sta mpl
        txa                             ; its line: 16 (x + 1) + 3
        asl
        asl
        asl
        asl
        clc
        adc #16 + 3
        tax
        ldy #8
@c:     sty mk2
        ldy mpl
        lda rbuf,y
        bne :+
        lda #$20                        ; (the name's end: spaces on)
        bne @put
:       inc mpl
        jsr sc_of
@put:   sta mlob,x
        inx
        ldy mk2
        dey
        bne @c
        ldx mslot
        inx
        cpx #MAXCAR
        bne @n
        inc mdirty
        rts

; An ASCII character (A-Z 0-9 -) as a screen code.
sc_of:  cmp #'A'
        bcc :+
        and #$1F
:       rts

; START: seed (4), players (mask), rate, delay, slot, NAMES: the race.
on_start:
        lda rbuf + 3                    ; the dice (never 0)
        bne :+
        lda #1
:       sta seed
        lda rbuf + 9
        sta delay
        lda #0
        sta played
        sta played + 1
        sta held
        sta held + 1
        sta playing
        sta sumc
        sta nacc
        sta mtk
        sta mopt
        lda #$FF
        sta sum_step
        sta sum_step + 1
        ldx #RING - 1                   ; no step held
:       txa
        eor #$80
        sta tag,x
        dex
        bpl :-
        lda rbuf + 7                    ; the cars: up to the highest player
        and #15
        tay
        lda hbit,y
        cmp #2
        bcs :+
        lda #2
:       pha
        lda rbuf + 10                   ; this machine's
        and #MAXCAR - 1
        sta nsx
        pla
        sta nsa
        lda #1                          ; (the race set up after net_fast:
        sta nsgo                        ; at 1 MHz it took frames, the road
        rts                             ; drawn half changed meanwhile)

; STEPS: the first (2), count, players (4), then 4 bytes a step: into the
; ring (by the step's low bits, tag), held: the first not in it.
on_steps:
        lda rbuf + 6
        cmp #MAXCAR
        beq :+
        rts
:       lda rbuf + 3
        sta tx
        lda rbuf + 4
        sta tx + 1
        lda rbuf + 5
        sta mk2
        beq @out
        ldx #7
@row:   sec                             ; ahead of played by less than RING?
        lda tx
        sbc played
        sta t0
        lda tx + 1
        sbc played + 1
        bne @skip
        lda t0
        cmp #RING
        bcs @skip
        lda tx
        and #RING - 1
        tay
        lda tx
        sta tag,y
        tya
        asl
        asl
        tay
        lda rbuf,x
        sta ring,y
        lda rbuf + 1,x
        sta ring + 1,y
        lda rbuf + 2,x
        sta ring + 2,y
        lda rbuf + 3,x
        sta ring + 3,y
@skip:  txa
        clc
        adc #4
        tax
        inc tx
        bne :+
        inc tx + 1
:       dec mk2
        bne @row
:       lda held                        ; held: the first step not in the ring
        and #RING - 1
        tay
        lda tag,y
        cmp held
        bne @out
        sec
        lda held
        sbc played
        cmp #RING
        bcs @out
        inc held
        bne :-
        inc held + 1
        jmp :-
@out:   rts

; A race's ticks this frame (X, Z when none): the ticks as the clock
; allows (50 a second, as alone: one a frame, not a step's two at once,
; which jerks the road) while their steps are here, one more when far
; behind; none until `delay' steps are held.  A step's second tick (mtk 1)
; needs no row.
net_ticks:
        sec                             ; held, not played (under RING)
        lda held
        sbc played
        sta mk2
        lda playing
        bne :+
        lda mk2
        cmp delay
        bcc @none
        lda #1
        sta playing
:       lda mk2                         ; the ticks here: two a step, and
        asl                             ; the second of the step begun
        ora mtk
        sta mk2
        ldx #0                          ; due: 50 a second, by the frames
        ldy dt
@f:     lda nacc
        clc
        adc #TICK_HZ
@t:     cmp fps_sec
        bcc @nf
        sbc fps_sec
        inx
        bne @t
@nf:    sta nacc
        dey
        bne @f
        stx mk3
        lda delay                       ; far behind (more than 2 delay + 3
        asl                             ; ticks after these): one more
        adc #3
        sta t0
        lda mk2
        sec
        sbc mk3
        bcc @cap
        cmp t0
        bcc @ok
        inc mk3
@ok:    lda mk3
        cmp mk2
        bcc :+
        beq :+
@cap:   lda mk2
:       cmp #7
        bcc :+
        lda #6
:       tax
        rts
@none:  ldx #0
        rts

; At a step's first tick (mp_tick): its row of sticks (absent: none) into
; minp; the checksum of the state after the last step, after every 25th.
net_row:
        lda played
        ora played + 1
        beq @nosum
        lda sumc
        bne :+
        jsr mp_sum
        lda t0
        sta sum_val
        lda t1
        sta sum_val + 1
        sec
        lda played
        sbc #1
        sta sum_step
        lda played + 1
        sbc #0
        sta sum_step + 1
:       inc sumc
        lda sumc
        cmp #25
        bcc @nosum
        lda #0
        sta sumc
@nosum: lda played                     ; (its tag stays: this step is never
        and #RING - 1                   ; wanted again.  Not slot + 128: that
        asl                             ; is the step 128 on, taken as here)
        asl
        tay
        ldx #0
@p:     lda ring,y
        cmp #$FF
        bne :+
        lda #0
:       sta minp,x
        and #MP_BOT
        sta mbt,x
        iny
        inx
        cpx #MAXCAR
        bne @p
        inc played
        bne :+
        inc played + 1
:       rts

; t1:t0: a checksum of the cars.
mp_sum: lda #0                          ; (every byte of the records: more
        sta t0                          ; than 128, so counted up)
        sta t1
        tax
:       lda t0
        eor cars,x
        clc
        adc #1
        sta t0
        lda t1
        clc
        adc cars,x
        sta t1
        inx
        cpx #MAXCAR * CVN
        bne :-
        rts

; --- the command interface (from the arena) ---------------------------------------
uci_issue:                              ; Y:X = command (length, bytes): send it, start it
        stx pp
        sty pp + 1
        ldy #0
        lda (pp),y
        sta mk3
:       iny
        lda (pp),y
        sta UCI_CMD
        cpy mk3
        bne :-
        lda #C_PUSH
        sta UCI_CTRL
        rts

uci_ready:                              ; carry set when the command has finished
        lda UCI_CTRL
        tax
        and #U_STATE
        cmp #$10
        beq :+
        txa
        and #U_BUSY
        bne :+
        sec
        rts
:       clc
        rts

uci_collect:                            ; the reply (up to 255 bytes) -> rbuf, rlen; status -> sbuf
        lda UCI_CTRL
        and #U_ERR
        beq :+
        lda #C_CLRERR
        sta UCI_CTRL
:       ldx #0
@data:  lda UCI_CTRL
        and #U_DATAAV
        beq @stat
        lda UCI_RESP
        cpx #255
        beq @data
        sta rbuf,x
        inx
        bne @data
@stat:  stx rlen
        ldx #0
@st:    lda UCI_CTRL
        and #U_STATAV
        beq @end
        lda UCI_STAT
        cpx #15
        bcs @st
        sta sbuf,x
        inx
        bne @st
@end:   lda #0
        sta sbuf,x
        lda UCI_CTRL                    ; acknowledge (the replies here are one block)
        and #U_STATE
        beq @idle
        lda #C_DACC
        sta UCI_CTRL
:       lda UCI_CTRL
        and #U_DACC
        bne :-
@idle:  rts

c_ident: .byte 2, NET_T, $01
RLY_HOST = 63                           ; a relay's host, at most (VICX.RLY)
.assert .strlen(RELAY_HOST) >= 1 .and .strlen(RELAY_HOST) <= RLY_HOST, error, "RELAY_HOST: 1-63 characters"
c_open:  .byte .strlen(RELAY_HOST) + 5, NET_T, N_UDP, <RELAY_PORT, >RELAY_PORT
c_host:  .byte RELAY_HOST, 0            ; (VICX.RLY's, if there is one)
         .res RLY_HOST - .strlen(RELAY_HOST), 0
.macro PADSTR text, n                   ; ASCII, padded with $00 to n bytes
.if .strlen(text) > 0
        .byte text
.endif
        .res n - .strlen(text), 0
.endmacro
hello:   .byte "H", 4, "RACR"           ; version 4: GAME, NAME, GROUP, token,
         PADSTR RACER_NAME, 8           ; COOKIE
         PADSTR RACER_GROUP, 4
         RACER_TOKEN
hello_ck: .res 8, 0                     ; the latest CHALLENGE's cookie
HELLO_LEN = * - hello                   ; 34
hbit:    .byte 1, 1, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4  ; players' mask: the cars
m_join:    SCR " JOINING RELAY  "      ; (the lobby's first line)
m_wait:    SCR " WAITING        "
m_count:   SCR " STARTING IN    "
                                        ; (m_nouci, m_nonet, m_conn, m_norep:
                                        ; elsewhere, MPCODE is full)
m_refused: SCR " RELAY SAID NO  "
m_taken:   SCR " NAME IS TAKEN  "
m_desync:  SCR "     DESYNC     "
ord_a:   SCR "SNRT"                     ; 1ST 2ND 3RD 4TH
ord_b:   SCR "TDDH"
msg_lap:   SCR "      LAP n     "
msg_fin:   SCR "  2ND   +6 PTS  "
msg_win:   SCR "YOU WIN  +10 PTS"      ; (all 16: centred, the flags outside)
txt_lap:   SCR "LAP  "
txt_pos:   SCR "POS   "
txt_time0:  SCR "TIME "
txt_stage0: SCR "STAGE "

mzp:     .byte posf, pos0, pos1, pos2, spdl, spdh, platl, plath, joy
.assert * - mzp = CVZ, error, "mzp: CVZ bytes"
.assert pos0 = posf + 1 && R_POS0 = 1, error, "a record's order"
car_ofs: .byte 0, CVN, 2 * CVN, 3 * CVN
grid_l:  .byte <-100, <100, <-100, <100 ; the start, two by two: across,
grid_h:  .byte >-100, >100, >-100, >100
grid_z:  .byte 2, 2, 0, 0               ; and along (256s: the front row 512
                                        ; on, clear of a bump)
bot_l:   .byte <-LANE, 0, <LANE, 0      ; the bots' lanes
bot_h:   .byte >-LANE, 0, >LANE, 0
pbank:   .byte 7, 8, 9, 10              ; the cars' colours: teal, red, yellow, white

.segment "HICODE"

; --- the menu -------------------------------------------------------------------
; Behind the demo, on a framed panel: START, SONG n (1-9, build.py's
; RACER_SONGS), TURBO (or 1 MHZ; MANUAL where the Ultimate's turbo
; registers are off), VOL n (0-9).  Either
; way on the stick moves the cursor; fire on START starts a game; on the
; others left, right and fire change it.  The title is the message; the
; lines are text sprites 0, 1, 3 and 6, moved there (layout); the panel is
; entries S_PANEL-S_PANEL+5, two patterns (racer_panel.bin) and their
; mirror images, copied into the turning pictures' slots while it shows.

menu_run:
        lda idone                       ; (VICX.ID: once, at the first menu)
        bne :+
        inc idone
        jsr id_load
        jsr rly_load
:       lda nmsg_t                      ; (the relay's answer shown a while)
        beq :+
        dec nmsg_t
        inc mdirty
:       lda nedit                       ; (typing the name: only that)
        beq :+
        jmp name_ed
:       lda mprev                       ; what is new this step
        eor #$FF
        and stk
        sta t0
        lda stk
        sta mprev
        lda t0                          ; (anything pressed: the lines again)
        beq :+
        inc mdirty
:       lda minfo                       ; the INFORMATION pages
        beq :+
        jmp info_run
:       lda t0
        and #JOY_UP
        beq :+
        lda msel
        beq :+
        dec msel
:       lda t0
        and #JOY_DOWN
        beq :+
        lda msel
        ldx mopt
        cmp mmax,x
        bcs :+
        inc msel
:       ldx msel
        lda mopt
        beq :+
        cmp #2
        bcc @opts
        jmp mp_menu                     ; (the lobby, MULTIPLAYER's, the scores)
:       txa                             ; the main lines: START GAME,
        bne :+                          ; MULTIPLAYER, OPTIONS, INFORMATION
        jmp @start
:
        dex
        bne :+
        lda t0                          ; MULTIPLAYER: the lobby
        and #JOY_FIRE
        bne @nj
        rts
@nj:    jmp mp_sub                      ; (JOIN RACE, HIGH SCORES, BACK)
:       dex
        bne :+
        lda t0                          ; OPTIONS: their lines
        and #JOY_FIRE | JOY_RIGHT
        beq @r1
        lda #1
        sta mopt
        lda #0
        sta msel
        rts
:       dex
        bne :+
        jmp info_enter
:       jmp name_go                     ; NAME: fire to type it
@opts:  txa                             ; the options: MUSIC, TURBO, VOLUME,
        bne :+                          ; GHOST, BACK
        jmp @stage
:       dex
        bne :+
        jmp @turbo
:       dex
        bne :+
        jmp @vol
:       dex
        bne @back
        lda t0                          ; GHOST ON / OFF
        and #JOY_LEFT | JOY_RIGHT | JOY_FIRE
        beq @r1
        lda opt_gh
        eor #1
        sta opt_gh
@r1:    rts
@back:  lda t0                          ; BACK: the main lines, on OPTIONS
        and #JOY_FIRE | JOY_LEFT
        beq @r1
        lda #0
        sta mopt
        lda #2
        sta msel
        rts
@vol:   lda t0                          ; VOLUME 0-9
        and #JOY_LEFT
        beq :+
        lda volume
        beq @rts
        dec volume
        jmp vol_set
:       lda t0
        and #JOY_RIGHT | JOY_FIRE
        beq @rts
        ldx volume
        inx
        cpx #10
        bcc :+
        lda t0                          ; (right stops at 9, fire goes round)
        and #JOY_FIRE
        beq @rts
        ldx #0
:       stx volume
        jmp vol_set
@start: lda t0
        and #JOY_FIRE
        beq @rts
        jmp new_game
@stage: lda t0                          ; SONG 1-9, at once
        and #JOY_LEFT
        beq :+
        lda msong
        beq @rts
        dec msong
        jmp song_set
:       lda t0
        and #JOY_RIGHT | JOY_FIRE
        beq @rts
        ldx msong
        inx
        cpx #NSONGS + 1                 ; (the songs, then NONE)
        bcc :+
        ldx #0
:       stx msong
        jmp song_set
@turbo: lda tmode                       ; TURBO / 1 MHZ
        beq @rts
        lda t0
        and #JOY_LEFT | JOY_RIGHT | JOY_FIRE
        beq @rts
        lda turbo
        eor #1
        sta turbo
        jmp turbo_set
@rts:   rts

; The CPU's speed by `turbo': the speed turbo_on found or set, or 1 MHz.
turbo_set:
        lda tmode
        cmp #2
        beq @d030
        lda tspeed
        ldx turbo
        bne :+
        and #$F0                        ; speed 0: 1 MHz (the badline bit kept)
:       sta $D031
        rts
@d030:  lda turbo
        sta $D030
        rts

; Song msong from its start (the music IRQ reads these: held off).
song_set:
        ldx msong
        cpx #NSONGS                     ; (NONE: nothing to set)
        bcc :+
        rts
:       php
        sei
        lda song_l,x
        sta sbase_l
        lda song_m,x
        sta sbase_m
        lda song_h,x
        sta sbase_h
        lda song_n,x
        sta spages
        lda #0
        sta mf
        sta mf + 1
        plp
        rts

vol_set:
        lda volume
        asl
        asl
        asl
        asl
        sta volx16
        rts

; The menu's four lines (mtxt, 16 characters each: START GAME, MUSIC and
; the song's name, TURBO and ON, OFF or MANUAL, VOLUME and 0-9), the cursor
; before the one chosen; the characters that changed (against mshown)
; blitted onto the panel from the 4-bit font (FONT4_V) by descriptor 0.
menu_draw:
        lda minfo                       ; (not over a page)
        bne :+
        lda mdirty                      ; (only when something changed: the
        bne :++                         ; demo's step is near two frames)
:       rts
:       lda #0
        sta mdirty
        ldx #79                         ; the lines: the main ones or the
        lda mopt                        ; options, or the lobby's
        bne @o
:       lda mtpl,x
        sta mtxt,x
        dex
        bpl :-
        bmi @cur
@o:     jsr mp_tpl                      ; (the others: carry set, no cursor)
        bcc @cur
        jmp @diff
@cur:   lda msel                        ; the cursor
        asl
        asl
        asl
        asl
        tax
        lda #$3E                        ; >
        sta mtxt,x
        lda mopt                        ; (the options' values; the main
        cmp #1                          ; lines: the name; MULTIPLAYER's:
        beq :+                          ; none)
        bcs @nd
        jsr name_show
@nd:    jmp @diff
:       lda msong                       ; the song's name: 7 characters
        asl
        asl
        asl
        sec
        sbc msong
        tax
        ldy #0
:       lda song_name,x
        sta mtxt + 9,y
        inx
        iny
        cpy #7
        bne :-
        ldx #7                          ; GHOST: OFF or ON
        lda opt_gh
        beq :+
        ldx #14
:       ldy #0
:       lda txt_tv,x
        sta mtxt + 48 + 9,y
        inx
        iny
        cpy #3
        bne :-
        ldx #0                          ; ON, OFF or MANUAL
        lda tmode
        beq :+
        ldx #14
        lda turbo
        bne :+
        ldx #7
:       ldy #0
:       lda txt_tv,x
        sta mtxt + 16 + 9,y
        inx
        iny
        cpy #7
        bne :-
        lda volume
        ora #$30
        sta mtxt + 32 + 9
@diff:  ; the characters that changed
        lda #0
        sta gfix                        ; (the descriptor set up yet)
        ldx #79
@ch:    lda mtxt,x
        cmp mshown,x
        beq @nx
        sta mshown,x
        jsr glyph4
@nx:    dex
        bpl @ch
        DMA_WAIT                        ; (descriptor 0 free again)
        rts

; Character X of mtxt (line X / 16, column X & 15) onto the panel.  Keeps X.
glyph4: stx gsave
        lda mtxt,x
        sta gcode
        txa                             ; the line's start + the column's
        lsr
        lsr
        lsr
        lsr
        tay
        txa
        and #15
        tax
        clc
        lda ml_l,y
        adc mc_l,x
        sta gd_l
        lda ml_m,y
        adc mc_m,x
        sta gd_m
        lda ml_h,y
        adc #0
        sta gd_h
        jsr g4blit
        ldx gsave
        rts

; Glyph gcode (a screen code) to gd (VRAM): 8x8 4-bit from the font, a row
; of 4 bytes into rows of 32 (a 64-pixel pattern), by descriptor 0, whose
; fixed part is set once a batch (gfix 0 at a batch's start).
g4blit: lda gfix
        bne :+
        inc gfix
        DMA_WAIT
        VICX_P0_SET VICX_DMADESC + VICX_D_OP, VICX_STEP_1
        lda #VICX_DMA_COPY
        sta VICX_P0_DATA
        lda #VICX_DMA_SRC_VRAM | VICX_DMA_DST_VRAM | VICX_DMA_2D
        sta VICX_P0_DATA
        VICX_P0_SET VICX_DMADESC + VICX_D_LEN, VICX_STEP_1
        lda #4                          ; 4 bytes, 8 rows, from rows of 4 to
        sta VICX_P0_DATA                ; rows of 32
        lda #0
        sta VICX_P0_DATA
        lda #8
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        lda #4
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        lda #32
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        sta VICX_P0_DATA                ; (fill, trans)
        sta VICX_P0_DATA
        lda #VICX_DMA_NONE
        sta VICX_P0_DATA
:       DMA_WAIT
        VICX_P0_SET VICX_DMADESC + VICX_D_SRC, VICX_STEP_1
        lda gcode                       ; FONT4_V + code * 32
        and #63
        asl
        asl
        asl
        asl
        asl
        sta VICX_P0_DATA                ; (FONT4_V's low byte is 0)
        lda gcode
        and #63
        lsr
        lsr
        lsr
        clc
        adc #>FONT4_V
        sta VICX_P0_DATA
        lda #^FONT4_V
        adc #0
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        lda gd_l
        sta VICX_P0_DATA
        lda gd_m
        sta VICX_P0_DATA
        lda gd_h
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        jmp dma_go

; Bytes from XRAM xs (24-bit) to TBUF, A of them (at most 255) or 308 with
; carry set (a page), by descriptor 0 (the CPU halts while it runs).
xfetch: php
        pha
        DMA_WAIT
        VICX_P0_SET VICX_DMADESC + VICX_D_OP, VICX_STEP_1
        lda #VICX_DMA_COPY
        sta VICX_P0_DATA
        lda #VICX_DMA_SRC_XRAM | VICX_DMA_DST_C64
        sta VICX_P0_DATA
        lda xs_l
        sta VICX_P0_DATA
        lda xs_m
        sta VICX_P0_DATA
        lda xs_h
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        lda #<TBUF
        sta VICX_P0_DATA
        lda #>TBUF
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        sta VICX_P0_DATA
        pla
        plp
        bcc :+
        lda #<INFO_PAGE
        sta VICX_P0_DATA
        lda #>INFO_PAGE
        bne :++
:       sta VICX_P0_DATA
        lda #0
:       sta VICX_P0_DATA
        VICX_P0_SET VICX_DMADESC + VICX_D_NEXT, VICX_STEP_1
        lda #VICX_DMA_NONE
        sta VICX_P0_DATA
        lda #0
        jsr dma_go
        DMA_WAIT
        rts

; The hint bar: on the INFORMATION pages only (how to turn them), drawn
; and shown when they open, hidden in the menu.
hint_upd:
        lda minfo
        cmp hshown
        bne :+
        rts
:       sta hshown
        tax
        beq @off
        lda #0
        jsr bar_draw
        lda #VICX_S_ON
        .byte $2C                       ; (BIT: skips the next)
@off:   lda #0
        ldx #3
:       ldy lay_e,x
        sta SPRTAB0 + VICX_S_YH,y
        sta SPRTAB1 + VICX_S_YH,y
        dex
        bpl :-
        rts

; Hint A (4 lines of 32) from XRAM onto the bar: character (l, c) at
; BAR_V + (c / 8) * 1024 + l * 256 + (c & 7) * 4.
bar_draw:
        lsr                             ; INFO + NPAGES * INFO_PAGE + A * 128
        tax                             ; (A / 2 the middle byte, its bit 0
        lda #0                          ; the low byte's bit 7)
        ror
        clc
        adc #<(INFO + NPAGES * INFO_PAGE)
        sta xs_l
        txa
        adc #>(INFO + NPAGES * INFO_PAGE)
        sta xs_m
        lda #^(INFO + NPAGES * INFO_PAGE)
        adc #0
        sta xs_h
        lda #INFO_HINT
        clc
        jsr xfetch
        lda #0
        sta gfix
        ldx #127
@c:     stx gsave
        lda TBUF,x
        sta gcode
        txa
        and #7
        asl
        asl
        sta gd_l
        txa                             ; (c / 8) * 4 + l
        and #$18
        lsr
        sta gd_m
        txa
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc gd_m
        adc #>BAR_V
        sta gd_m
        lda #^BAR_V
        sta gd_h
        jsr g4blit
        ldx gsave
        dex
        bpl @c
        DMA_WAIT
        rts

; INFORMATION: fire on its line opens the pages (the panel without the
; title, page 1); left and right turn them, fire goes back to the menu.
info_enter:
        lda t0
        and #JOY_FIRE
        bne :+
        rts
:       lda #1
        sta minfo
        lda #0
        sta ipage
        XRAM_TO_VRAM PANEL2, PANEL_V, PANEL2_LEN
        jmp info_page
info_run:
        lda t0
        and #JOY_LEFT
        beq :+
        lda ipage
        beq @r
        dec ipage
        jmp info_page
:       lda t0
        and #JOY_RIGHT
        beq :+
        lda ipage
        cmp #NPAGES - 1
        bcs @r
        inc ipage
        jmp info_page
:       lda t0
        and #JOY_FIRE
        beq @r
        lda #0
        sta minfo
        jmp panel_show
@r:     rts

; Page ipage (14 lines of 22) from XRAM onto the panel at (8, 8): line l,
; column c at il[l] + ic[c].
info_page:
        lda ipage
        tax
        lda pg_l,x
        clc
        adc #<INFO
        sta xs_l
        lda pg_m,x
        adc #>INFO
        sta xs_m
        lda #^INFO
        adc #0
        sta xs_h
        sec
        jsr xfetch
        lda #0
        sta gfix
        sta ii                          ; the character in TBUF (iip: past 255)
        sta iip
        sta il
@ln:    lda #0
        sta ic
@cl:    ldx ii
        lda iip
        bne :+
        lda TBUF,x
        jmp :++
:       lda TBUF + 256,x
:       sta gcode
        ldy il
        ldx ic
        clc
        lda il_l,y
        adc ic_l,x
        sta gd_l
        lda il_m,y
        adc ic_m,x
        sta gd_m
        lda il_h,y
        sta gd_h
        jsr g4blit
        inc ii
        bne :+
        inc iip
:       inc ic
        lda ic
        cmp #22
        bne @cl
        inc il
        lda il
        cmp #14
        bne @ln
        lda #0
        sta iip
        DMA_WAIT
        rts

; Text sprites 0, 1, 3 and 6: TIME, STAGE, the speed and the score in the
; game (A = 0), the hint bar's four pieces behind the menu (1), in both
; sprite tables.
layout: cmp #0
        bne @menu
        ldx #3
@g:     ldy lay_e,x
        lda #8
        sta t0
:       lda txt_spr,y
        sta SPRTAB0,y
        sta SPRTAB1,y
        iny
        dec t0
        bne :-
        dex
        bpl @g
        rts
@menu:  ldx #3
@m:     ldy lay_e,x
        stx t1
        txa
        asl
        asl
        asl
        tax
        lda #8
        sta t0
:       lda bar_spr,x
        sta SPRTAB0,y
        sta SPRTAB1,y
        inx
        iny
        dec t0
        bne :-
        ldx t1
        dex
        bpl @m
        rts

; The panel's entries into both tables (off), the 4-bit font (from the
; character ROM's copy, CHARS: white on the panel's ground, through LD_IN,
; free once the data is loaded), and the music at full volume.
menu_init:
        XRAM_TO_VRAM BOLT, BOLT_V, BOLT_LEN     ; (and lightning's bolt)
        ldx #6 * 8 - 1
:       lda panel_tab,x
        sta SPRTAB0 + S_PANEL * 8,x
        sta SPRTAB1 + S_PANEL * 8,x
        dex
        bpl :-
        lda #<CHARS
        sta ptr
        lda #>CHARS
        sta ptr + 1
        lda #<LD_IN
        sta pp
        lda #>LD_IN
        sta pp + 1
        lda #8                          ; 512 bytes: 8 pieces of 64, each
        sta t3                          ; to 256
@chunk: ldy #0
@by:    lda (ptr),y
        sta t0
        tya
        pha
        asl                             ; its 4 bytes at (pp) + y * 4
        asl
        tay
        lda #4
        sta t1
:       lda #0                          ; two pixels: bits 7-6
        asl t0
        rol
        asl t0
        rol
        tax
        lda f4pair,x
        sta (pp),y
        iny
        dec t1
        bne :-
        pla
        tay
        iny
        cpy #64
        bne @by
        clc
        lda ptr
        adc #64
        sta ptr
        bcc :+
        inc ptr + 1
:       inc pp + 1
        dec t3
        bne @chunk
        DMA_DESC 0, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM, LD_IN, FONT4_V, 2048, 0, 0, 0, 0, 0, VICX_DMA_NONE
        lda #0
        sta VICX_DMA_CMD
        DMA_WAIT
        DMA_DESC 0, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_XRAM, LD_IN, FONTX, 2048, 0, 0, 0, 0, 0, VICX_DMA_NONE
        lda #0                          ; (and a copy: a game's weather
        sta VICX_DMA_CMD                ; borrows its VRAM)
        DMA_WAIT
        jsr song_set                    ; the first song
        lda #9
        sta volume
        jmp vol_set

; The panel into objects 13-15's slots (the demo uses objects 0-12 now),
; all its lines to be drawn.
panel_show:
        XRAM_TO_VRAM FONTX, FONT4_V, 2048         ; (after a game's weather)
        ldx #6 * 8 - 1                  ; the panel's entries (the weather
:       lda panel_tab,x                 ; used them in the game)
        sta SPRTAB0 + S_PANEL * 8,x
        sta SPRTAB1 + S_PANEL * 8,x
        dex
        bpl :-
        XRAM_TO_VRAM PANEL, PANEL_V, PANEL_LEN
        ldx #79
        lda #$FF
:       sta mshown,x
        dex
        bpl :-
        lda #1
        sta panel_ok
        sta mdirty
        lda #$FF                        ; (the bar's slots were an object's)
        sta hshown
        rts

; The panel on in this step's table while the menu shows, else off.
panel_vis:
        lda #0                          ; the bolt off (lightning: on)
        ldy #S_BOLT * 8 + VICX_S_YH
        sta (spt),y
        ldx state
        cpx #ST_DEMO
        bne :+
        ldx panel_ok
        beq :+
        lda #VICX_S_ON
:       ldx #5
        ldy #S_PANEL * 8 + VICX_S_YH
:       sta (spt),y
        pha
        tya
        clc
        adc #8
        tay
        pla
        dex
        bpl :-
        jmp weather_spr                 ; (the drops: on in a game, else off)

.segment "WXCODE"
; --- weather ----------------------------------------------------------------------
; Rain (the coast, the night) or snow (the snow stage), now and then (by
; chance, light, medium or heavy), in a game: drops, each its own small
; sprite (entries S_DROP on, last, so on a crowded line they are what
; drops out), falling at their own speeds from random places, again from
; the top when past the bottom.  As many as the chip has entries for
; (CAP_SPR; the C64U 64: 32 drops), fewer where it shows 16 a line
; (CAP_SPRLINE).  Their patterns take the menu font's VRAM in a game (put
; back with the menu).  This code runs at $B200 (WXCODE, copied there at
; the start).  Only to look at: nothing in the game depends on it, and its
; dice are its own (vrand).

; At the start: how many drops (dmax), the table's length, the drops'
; entries off.
wx_init:
        lda VICX_CAP_SPR                ; (0: 256)
        beq @big
        sec
        sbc #S_DROP
        cmp #NDROP
        bcc :+
@big:   lda #NDROP
:       sta dmax
        clc                             ; spr_len = (S_DROP + dmax) * 8
        adc #S_DROP
        ldx #0
        stx spr_len + 1
        asl
        rol spr_len + 1
        asl
        rol spr_len + 1
        asl
        rol spr_len + 1
        sta spr_len
        lda VICX_CAP_SPRLINE
        sta sprline
        lda #1                          ; (vrand: never 0)
        sta vseed
        ldy #0                          ; dry
        jsr wx_grip
        ldx #0
        txa
:       sta SPRTAB0 + 256,x
        sta SPRTAB0 + 512,x
        sta SPRTAB1 + 256,x
        sta SPRTAB1 + 512,x
        inx
        bne :-
        rts

; The stage's weather (wx_stage, by its chance), light, medium or heavy.
weather_set:
        lda #0
.ifdef RACER_DRY
        sta wkind                       ; (test: no weather)
        jmp wx_road
.endif
        ldx stage
        lda wx_stage,x
        sta wkind
        beq :+
        jsr rand
        cmp wx_chance,x
        bcc :++
        lda #0
        sta wkind
:       jmp wx_road
:       jsr rand                        ; light, medium or heavy (0-2)
        and #3
        cmp #3
        bne :+
        lda #1
:       sta wlevel
; The patterns in, the drops anywhere on the screen.
wx_load:
        XRAM_TO_VRAM WX, WX_V, WX_LEN
        ldx dmax
        dex
:       jsr drop_new
        jsr vrand
        sta pyl,x
        jsr vrand
        sta pph,x
        dex
        bpl :-
        jmp wx_road

; Drop X anew at the top (32 lines over the window): x 0-382, its speed
; and pattern, a flake either way round.  Uses A, Y.
drop_new:
:       jsr vrand
        cmp #192
        bcs :-
        asl
        sta pxl,x
        lda #0
        rol
        sta pxh,x
        lda #0
        sta pyl,x
        sta pyh,x
        jsr vrand
        sta wtmp
        and #3
        tay
        lda wkind
        cmp #2
        bcs @snow
        lda rspd4,y
        sta psp,x
        lda rpat4,y
        sta ppt,x
        lda #0
        sta pfl,x
        rts
@snow:  lda sspd4,y
        sta psp,x
        lda wtmp
        lsr
        lsr
        and #3
        tay
        lda spat4,y
        sta ppt,x
        lda wtmp
        and #VICX_S_FLIPX
        sta pfl,x
        lda pxl,x                       ; (double width: x 0-318)
        cmp #<320
        lda pxh,x
        sbc #>320
        bcc :+
        lda #0
        sta pxh,x
:       rts

; Lightning in the night stage (stage 4): now and then (1 step in 80) its
; colours lit up (FLASH) for 2 steps, then back (PAL), not while a fade
; runs (descriptor 0, its source changed and run again).
lightning:
        lda fade_t
        beq :+
        lda #0                          ; (a fade: it sets the colours)
        sta lflash
lt_r:   rts
:       lda lflash
        beq @new
        dec lflash
        beq @out
        jsr bolt_on                     ; 5 steps the bolt, and from the
        lda lflash                      ; third, 2 steps the flash
        cmp #2
        bne lt_r
        lda #<FLASH
        ldx #>FLASH
        ldy #^FLASH
        jmp pal_src
@out:   lda #<(PAL + 3 * 960)           ; out: the stage's own colours
        ldx #>(PAL + 3 * 960)
        ldy #^(PAL + 3 * 960)
        jsr pal_src
        jmp wx_road                     ; (and the road wet again)
@new:   lda stage
        cmp #3
        bne lt_r
        jsr vrand
        cmp #3
        bcs lt_r
@hit:   lda #5
        sta lflash
        jsr vrand                       ; where: x 40-295, either way round
        sta bolt_x
        jsr vrand
        and #VICX_S_FLIPX
        sta bolt_f
        ; falls into bolt_on

; The bolt in this step's table, its foot 20 lines over the horizon
; (HORIZON - skyv on the window).
bolt_on:
        ldy #S_BOLT * 8
        clc
        lda bolt_x
        adc #40
        sta (spt),y
        iny
        lda #0
        adc #0
        ora #VICX_SW_16 | VICX_SH_64
        ora bolt_f
        sta (spt),y
        iny
        sec
        lda #<(HORIZON - 84)
        sbc skyv
        sta (spt),y
        iny
        lda #>(HORIZON - 84)
        sbc skyv + 1
        and #3
        ora #VICX_S_ON
        sta (spt),y
        iny
        lda #<P_BOLT
        sta (spt),y
        iny
        lda #>P_BOLT
        sta (spt),y
        iny
        lda #7 | VICX_S_DOUBLE
        sta (spt),y
        iny
        lda #0
        sta (spt),y
        rts

; The weather's own dice (not the game's: only to look at).
vrand:  lda vseed + 1                    ; (a 16-bit xorshift, 7 9 8;
        lsr                             ; never 0)
        lda vseed
        ror
        eor vseed + 1
        sta vseed + 1
        ror
        eor vseed
        sta vseed
        eor vseed + 1
        sta vseed + 1
        rts

; The stage colours (16-111) from XRAM Y:X:A, by descriptor 0.
pal_src:
        sta t0
        stx t1
        sty t2
        XRAM_TO_VRAM PAL, VICX_PALETTE + 16 * 4, 96 * 4
        VICX_P0_SET VICX_DMADESC + 2, VICX_STEP_1
        lda t0
        sta VICX_P0_DATA
        lda t1
        sta VICX_P0_DATA
        lda t2
        sta VICX_P0_DATA
        lda #0
        jsr dma_go
        DMA_WAIT
        rts

; The grip for weather Y (0 dry, 1 rain, 2 snow): the steering's step,
; the brakes, the curve's push (more: wx_push).
wx_grip:
        lda grip_st,y
        sta gstep
        eor #$FF
        clc
        adc #1
        sta gstepn
        lda grip_br,y
        sta gbrake
        sty gpush
        rts

; (physics) In the wet the curve pushes harder: + cent / 4 in rain, + cent
; / 2 in snow, off plat.  Returns A = plath (its flags).  Uses A, X.
wx_push:
        ldx gpush
        beq @r
        lda cent + 1
        sta wpl + 1
        lda cent
        sta wpl
        lda push_sh - 1,x               ; (rain: two halvings, snow: one)
        tax
:       lda wpl + 1
        cmp #$80
        ror wpl + 1
        ror wpl
        dex
        bne :-
        sec
        lda platl
        sbc wpl
        sta platl
        lda plath
        sbc wpl + 1
        sta plath
@r:     lda plath
        rts

; The road's colours (16-47) for the weather in a game: wet or snowy
; (WET, by stage), else the stage's own (PAL).  Descriptor 0.
wx_road:
        lda state
        cmp #ST_PLAY
        beq :+
        rts
:       DMA_WAIT
        lda wkind
        beq @dry
        lda stage                       ; WET + (stage * 2 + kind - 1) * 128
        asl
        clc
        adc wkind
        sec
        sbc #1
        lsr
        sta t1
        lda #0
        ror
        clc
        adc #<WET
        sta t0
        lda t1
        adc #>WET
        sta t1
        lda #^WET
        adc #0
        sta t2
        jmp @go
@dry:   ldx stage
        lda pal_sl,x
        sta t0
        lda pal_sm,x
        sta t1
        lda pal_sh,x
        sta t2
@go:    XRAM_TO_VRAM PAL, VICX_PALETTE + 16 * 4, 32 * 4
        VICX_P0_SET VICX_DMADESC + 2, VICX_STEP_1
        lda t0
        sta VICX_P0_DATA
        lda t1
        sta VICX_P0_DATA
        lda t2
        sta VICX_P0_DATA
        lda #0
        jsr dma_go
        DMA_WAIT
        rts

; Each step (from panel_vis): the drops move and go into this step's
; table, wn of them on (none in the demo), the rest of dmax off.
weather_spr:
        ldy #0                          ; the grip: the weather's in a game
        lda state
        cmp #ST_PLAY
        bne :+
        ldy wkind
:       jsr wx_grip
        lda #0
        sta wn
        lda state
        cmp #ST_DEMO
        beq @go
        jsr lightning
        ldx wkind
        beq @go
        lda wx_kind0 - 1,x              ; how many: by kind and level,
        clc                             ; fewer on 16 a line, to dmax
        adc wlevel
        tay
        lda sprline
        cmp #32
        bcc :+
        tya
        adc #6 - 1
        tay
:       lda wn_tab,y
        cmp dmax
        bcc :+
        lda dmax
:       sta wn
        ldy #VICX_SW_16 | VICX_SH_32    ; their size: rain 16x32, snow
        ldx #7                          ; 16x16 at double width
        lda wkind
        cmp #2
        bcc :+
        ldy #VICX_SW_16 | VICX_SH_16
        ldx #7 | VICX_S_DOUBLE
:       sty wsize
        stx wattr
@go:    lda #0                          ; ptr: entry S_DROP (the table's
        sta ptr                         ; second page)
        ldy spt + 1
        iny
        sty ptr + 1
        ldy #0
        ldx #0
@one:   cpx dmax
        bcc :+
        rts
:       cpx wn
        bcs @off
        sty wysave
        jsr drop_move
        ldy wysave
        lda wdxl
        sta (ptr),y
        iny
        lda wdxh
        and #3
        ora wsize
        ora pfl,x
        sta (ptr),y
        iny
        sec                             ; y - 32
        lda pyl,x
        sbc #32
        sta (ptr),y
        iny
        lda pyh,x
        sbc #0
        and #3
        ora #VICX_S_ON
        sta (ptr),y
        iny
        lda ppt,x
        sta (ptr),y
        iny
        lda #>P_WX
        sta (ptr),y
        iny
        lda wattr
        sta (ptr),y
        iny
        lda #0
        sta (ptr),y
        iny
        jmp @next
@off:   iny
        iny
        iny
        lda #0
        sta (ptr),y
        iny
        iny
        iny
        iny
        iny
@next:  bne :+                          ; (a page on)
        inc ptr + 1
:       inx
        jmp @one

; Drop X a step on: down its speed a frame, rain across a quarter of it
; (its slant), snow swaying (wdx: where it shows); past the bottom anew,
; rain off the right in again at the left.  Uses A, Y.
drop_move:
        lda dt
        sta wcnt
@fr:    clc
        lda pyl,x
        adc psp,x
        sta pyl,x
        bcc :+
        inc pyh,x
:       lda wkind
        cmp #2
        bcs :+
        lda psp,x
        lsr
        lsr
        clc
        adc pxl,x
        sta pxl,x
        bcc :+
        inc pxh,x
:       dec wcnt
        bne @fr
        lda pxl,x                       ; where it shows: x, and for snow
        sta wdxl                        ; a sway (a sine, its own phase and
        lda pxh,x                       ; pace: 1 or 2 a frame)
        sta wdxh
        lda wkind
        cmp #2
        bcc @chk
        lda dt
        ldy pfl,x
        beq :+
        asl
:       clc
        adc pph,x
        sta pph,x
        lsr
        lsr
        tay
        lda swt,y
        ldy #0
        cmp #$80
        bcc :+
        dey
:       clc
        adc wdxl
        sta wdxl
        tya
        adc wdxh
        sta wdxh
@chk:   lda pyh,x                       ; past line 304 (272 + 32): anew
        beq :+
        lda pyl,x
        cmp #<304
        bcc :+
        jmp drop_new
:       lda pxh,x                       ; x 400-511: in at the left
        cmp #1
        bne :+
        lda pxl,x
        cmp #<400
        bcc :+
        sbc #<400
        sta pxl,x
        lda #0
        sta pxh,x
:       rts

; --- traffic and nitro ------------------------------------------------------------
; (Also here at $B200, with the weather.)  The traffic: NRIV vehicles of
; three types (rk_*): fast cars, slow cars and box trucks; some cars change
; lanes now and then.  Nitro: charges (NOS_N0 a game, one more a
; checkpoint, NOS_MAX at most), fired by a double tap of fire or the key
; N; a burn of NOS_T frames pulls to NOS_TOP, then the speed eases back to
; MAXSPD.  All from the game's state, its dice (rand) and its frames, so
; the same everywhere (for a game over the network, later).
NOS_N0  = 3
NOS_MAX = 5
NOS_T   = 150                   ; frames a burn (3 s on PAL)
NOS_TOP = 44                    ; its top speed (440 km/h)
NOS_ACC = 96                    ; its pull, 256ths a frame (+ a kick
NOS_KICK = 3                    ; of this at once)
NOS_EASE = 24                   ; after it: back to MAXSPD by this a frame
NOS_TAP = 12                    ; frames between a release and the press
LC_V    = 6                     ; a lane change: units a frame across

; Rival X: a type (rk_*: its kind and speed), a lane, a colour; a car of
; the faster two types changes lanes half the time (r_lc: the frames to the
; next change, 0 never).
rival:  lda #0
        sta o_vis,x
        sta o_flip,x
        sta o_zf,x
        sta r_mv,x
        sta r_lc,x
        lda #1
        sta o_act,x
        lda #$FF
        sta o_size,x
        jsr rand                        ; the lane: 0-2 (3: the middle)
        and #3
        cmp #3
        bne :+
        lda #1
:       sta r_ln,x
        tay
        lda lane_lo,y
        sta o_latl,x
        lda lane_hi,y
        sta o_lath,x
        jsr rand                        ; the type
        and #7
        sta t1
        tay
        lda rk_kind,y
        sta o_kind,x
        lda rk_spd,y
        sta t0
        jsr rand
        sta o_spdl,x
        and #3                          ; its speed: + 0-3
        clc
        adc t0
        sta o_spdh,x
        jsr rand                        ; banks 8-10
        and #3
        cmp #3
        bne :+
        lda #0
:       clc
        adc #8
        sta o_bank,x
        lda o_kind,x                    ; a car: half of them change lanes
        bne @done
        jsr rand
        lsr
        bcc @done
        and #63
        adc #40
        sta r_lc,x
@done:  rts

; Each frame: the lane changes.  A changer's time up: when it is well
; ahead of the car (2048 at least: seen coming) and the next lane is clear
; near it, it moves over (r_mv, LC_V a frame); else it tries again soon.
traffic:
        ldx #NRIV - 1
@r:     lda o_act,x
        beq @next
        lda r_mv,x
        bne @move
        lda r_lc,x
        beq @next
        dec r_lc,x
        bne @next
        jsr lc_try
        jmp @next
@move:  ldy #0                          ; across by r_mv
        cmp #$80
        bcc :+
        dey
:       clc
        adc o_latl,x
        sta o_latl,x
        tya
        adc o_lath,x
        sta o_lath,x
        ldy r_ln,x                      ; there?  (lat - the lane's) with
        sec                             ; r_mv's sign, or 0: there
        lda o_latl,x
        sbc lane_lo,y
        sta t0
        lda o_lath,x
        sbc lane_hi,y
        bne :+
        ldy t0
        beq @there
:       eor r_mv,x
        bmi @next
@there: ldy r_ln,x
        lda lane_lo,y
        sta o_latl,x
        lda lane_hi,y
        sta o_lath,x
        lda #0
        sta r_mv,x
        jsr rand                        ; the next in 1.5-4 s
        and #127
        adc #72
        sta r_lc,x
@next:  dex
        bpl @r
        rts

; Rival X's lane change, if it can now (keeps X; not t3: physics'
; frame count).
lc_try: sec                             ; well ahead of the car?
        lda o_z0,x
        sbc pos0
        lda o_z1,x
        sbc pos1
        sta t0
        lda o_z2,x
        sbc pos2
        bne @later
        lda t0
        cmp #>2048
        bcc @later
        ldy r_ln,x                      ; the lane: the middle from a side,
        lda #1                          ; a side from the middle
        cpy #1
        bne :+
        jsr rand
        and #2
:       sta t1
        stx t2                          ; that lane clear within 1536?
        ldy #NRIV - 1
@o:     cpy t2
        beq @on
        lda o_act,y
        beq @on
        lda r_ln,y
        cmp t1
        bne @on
        sec
        lda o_z0,y
        sbc o_z0,x
        lda o_z1,y
        sbc o_z1,x
        sta kk
        lda o_z2,y
        sbc o_z2,x
        beq @pos
        cmp #$FF
        bne @on
        lda kk
        cmp #<-6
        bcs @later
        bcc @on
@pos:   lda kk
        cmp #6
        bcc @later
@on:    dey
        bpl @o
        ldy #LC_V                       ; go: right if the lane is
        lda t1                          ; further right
        cmp r_ln,x
        bcs :+
        ldy #<-LC_V
:       sta r_ln,x
        tya
        sta r_mv,x
        rts
@later: lda #16                         ; try again soon
        sta r_lc,x
        rts

; A game: the charges, then the stage's weather.
nos_new:
        lda #NOS_N0
        sta nos_n
        lda #0
        sta nos_t
        sta tap_t
        lda #JOY_FIRE                   ; (fire held from the menu: not a tap)
        sta f_was
        lda #0
        sta qmode
        sta cp_n
        sta air
        sta lift
        sta lift + 1
        sta vz
        sta vz + 1
        sta land_t
        sta score
        lda #0
        sta score + 1
        sta score + 2
        lda pos1                        ; (the block driven from)
        and #$FC
        sta sc_b
        jsr gh_new                      ; (the ghost, the recording)
        jsr weather_set
        ldx #0                          ; the SCORE label: 8 glyphs to LBL_V
@lbl:   stx sc_x
        txa
        asl
        asl
        asl
        sta tdst
        lda #>LBL_V
        sta tdst + 1
        lda txt_score,x
        jsr blit_g
        ldx sc_x
        inx
        cpx #8
        bne @lbl
        rts

; A checkpoint in a game: the time it gives, CP_T0 s at the first, CP_DT
; less at each after, CP_MIN at least (the game gets harder); CHECKPOINT
; +nn; then nitro's charge and the stage's weather.
CP_T0   = 20
CP_DT   = 1
CP_MIN  = 12
cp_time:
        lda #CP_T0
        ldx cp_n
        beq @b
:       sec
        sbc #CP_DT
        dex
        bne :-
@b:     cmp #CP_MIN
        bcs :+
        lda #CP_MIN
:       sta cp_b
        lda cp_n                        ; (counted to where it stops mattering)
        cmp #(CP_T0 - CP_MIN) / CP_DT
        bcs :+
        inc cp_n
:       lda tsec
        clc
        adc cp_b
        cmp #100
        bcc :+
        lda #99
:       sta tsec
        ldy #15                         ; CHECKPOINT +nn
:       lda msg_cpb,y
        sta msg_buf,y
        dey
        bpl :-
        lda cp_b
        jsr two
        stx msg_buf + 13
        sta msg_buf + 14
        lda #<msg_buf
        ldx #>msg_buf
        jsr message
        lda #SC_CP_LO                   ; and its points
        ldx #SC_CP_MID
        jsr sc_add
        ; falls into nos_cp

; A checkpoint: a charge more, then the stage's weather.
nos_cp: lda nos_n
        cmp #NOS_MAX
        bcs :+
        inc nos_n
:       jmp weather_set

; Each step of a game: a double tap of fire (a press at most NOS_TAP
; frames after a release, when moving) or the key N fires a charge.
nos_step:
        lda qmode                       ; (not while QUIT? asks: N is no; in a
        ora mp                          ; race: mp_nos, by the tick)
        beq :+
        rts
:       jsr sc_dist                     ; (the score's distance)
.ifdef RACER_TUP
        lda tsec                        ; (test: RACER_TUP s at most: TIME UP soon)
        cmp #RACER_TUP + 1
        bcc :+
        lda #RACER_TUP
        sta tsec
:
.endif
        lda crash                       ; (a spin ends the burn)
        beq :+
        lda #0
        sta nos_t
:       lda tap_t
        sec
        sbc dt
        bcs :+
        lda #0
:       sta tap_t
        lda #$FF                        ; N: column 4, row 7
        sta $DC02
        lda #$EF
        sta $DC00
        lda $DC01
        ldx #0
        stx $DC02
        eor #$FF
        and #$80                        ; ($80: down)
        tay
        lda n_was
        sty n_was
        bne @tap                        ; (held: not again)
        tya
        bne @go
@tap:
.ifdef RACER_NOS
  .ifdef RACER_GHOST
        lda gh_on                       ; (test: not against the ghost)
        bne :+
  .endif
        lda spdh                        ; (test: at the top, at once)
        cmp #>MAXSPD - 1
        bcs @go
:
.endif
        lda joy
        and #JOY_FIRE
        tax
        eor f_was
        beq @done                       ; (no change)
        stx f_was
        txa
        beq @rel
        lda tap_t                       ; a press: soon after a release?
        beq @done
        lda #0
        sta tap_t
        beq @go
@rel:   lda spdh                        ; a release, moving: the window
        cmp #8                          ; opens
        bcc @done
        lda #NOS_TAP
        sta tap_t
@done:  rts
@go:    lda nos_n                       ; a charge left, not burning, no
        beq @done                       ; spin or bump just now
        lda nos_t
        bne @done
        lda crash
        bne @done
        lda hit_t
        cmp #20
        bcs @done
        dec nos_n
        lda #NOS_T
        sta nos_t
        lda spdh                        ; the kick
        clc
        adc #NOS_KICK
        sta spdh
        lda #<msg_nos
        ldx #>msg_nos
        jmp message

; Each step, before physics: RUN/STOP in a game asks QUIT GAME? Y/N, the
; game frozen (carry set: no physics this step) until Y (back to the
; menu), N or RUN/STOP again.
q_run:  lda state
        cmp #ST_PLAY
        bne @go
.ifdef RACER_QUIT
        inc q_t                         ; (test: the steps of the game)
        bne :+
        dec q_t
:
.endif
        lda #$7F                        ; RUN/STOP: column 7, row 7
        jsr krow
        and #$80
        tay
        lda s_was
        sty s_was
        bne @held
        tya
        beq @held
        lda qmode                       ; just pressed: ask, or stop asking
        eor #1
        sta qmode
        beq @no
        lda #<msg_quit
        ldx #>msg_quit
        jsr message
@held:  lda qmode
        beq @go
        lda #$F7                        ; Y: column 3, row 1
        jsr krow
        and #$02
        beq :+
        lda #0
        sta qmode
        clc                             ; (not this game: the ghost off)
        jsr gh_end
        jsr new_demo                    ; back to the menu
        clc
        rts
:       lda #$EF                        ; N: column 4, row 7
        jsr krow
        and #$80
        beq :+
        sta n_was                       ; (held: no nitro after)
@no:    lda #0
        sta qmode
        sta msg_t
@go:    clc
        rts
:       lda #100                        ; (the question stays)
        sta msg_t
        sec
        rts

; --- the score -------------------------------------------------------------------
; Six BCD digits (score, score + 2 the highest), in a game only: SC_BLK a
; block of road driven (1024 units), a car passed SC_CAR, a truck
; SC_TRUCK (when it falls far behind: once, however often it was passed),
; a checkpoint SC_CP.  From the game's state alone (the same everywhere,
; for a high-score table over the network, later).
SC_BLK    = $10                 ; (BCD)
SC_CP_LO  = $00                 ; 1000
SC_CP_MID = $10

; Add A (the low two digits) and X (the middle two), BCD.  Uses A, X.
sc_add: ldy state
        cpy #ST_PLAY
        bne @no
        php                             ; (decimal mode: the IRQs must not
        sei                             ; run in it)
        sed
        clc
        adc score
        sta score
        txa
        adc score + 1
        sta score + 1
        lda #0
        adc score + 2
        sta score + 2
        bcc :+
        lda #$99                        ; (999999 at most)
        sta score
        sta score + 1
        sta score + 2
:       plp
@no:    rts

; Each step: a new block driven.
sc_dist:
        lda pos1
        and #$FC
        cmp sc_b
        beq :+
        sta sc_b
        lda #SC_BLK
        ldx #0
        jmp sc_add
:       rts

; Rival X passed (it fell far behind).  Keeps X.
sc_pass:
        stx sc_x
        ldy o_kind,x
        lda sc_plo,y
        ldx sc_pmid,y
        jsr sc_add
        ldx sc_x
        rts
sc_plo:  .byte $50, $00         ; a car 50, a truck 100
sc_pmid: .byte $00, $01

; The HUD's score: six digits, under the SCORE label.
sc_hud: lda mp                          ; (a race: the gap there, mp_hud)
        beq :+
        rts
:       lda #$20
        sta HUDTXT + 48
        sta HUDTXT + 49
        ldx #2
        ldy #0
:       lda score,x
        lsr
        lsr
        lsr
        lsr
        ora #$30
        sta HUDTXT + 50,y
        iny
        lda score,x
        and #$0F
        ora #$30
        sta HUDTXT + 50,y
        iny
        dex
        bpl :-
        rts

; TIME UP: a new best score says so.
sc_over:
        ldx #2                          ; score > best?
:       lda score,x
        cmp best,x
        bne :+
        dex
        bpl :-
        bmi @over                       ; (the same)
:       bcc @over
        ldx #2
:       lda score,x
        sta best,x
        dex
        bpl :-
        sec                             ; (this game: the ghost)
        jsr gh_end
.ifdef RACER_GHOST
        jsr new_game                    ; (test: a game again, at once)
.endif
        lda #<msg_best
        ldx #>msg_best
        jmp message
@over:  clc
        jsr gh_end
        lda #<msg_over
        ldx #>msg_over
        jmp message

; --- jumps -------------------------------------------------------------------------
; Over a crest at speed the car leaves the road: each frame the road under
; the car rises by vr (its speed times the block's grade: blk_gq, the grade
; * 2/3, so vr = speed * gq / 256, 8.8 units); on the road the car's own
; rise vz is vr, until the road falls away faster than gravity (JUMP_G)
; can pull the car down with it: then it flies, vz losing JUMP_G a frame,
; its height over the road (lift, 8.8) growing by vz - vr, till it lands.
; High up (JUMP_HI units) it neither steers nor hits anything (traffic, ice
; and oil pass under).  A flight of JUMP_PTS frames scores 100, of
; JUMP_BIG 1000 with BIG AIR and its points on the message (a race: BIG
; AIR alone), and 500 more for each JUMP_MORE frames on (5000 at most).
; All from the game's state (the same everywhere).  The block: the car's,
; 410 units ahead of the camera.
JUMP_G   = 115                  ; gravity, 256ths of a unit a frame a frame
JUMP_HI  = 3
JUMP_PTS = 10
JUMP_BIG = 30
JUMP_MORE = 10
AIR_MAX  = 8
jump:   clc                             ; the car's block: (pos + 410) / 1024
        lda pos0
        adc #<410
        lda pos1
        adc #>410
        sta t2
        lda pos2
        adc #0
        lsr
        ror t2
        lsr
        ror t2
        ldy t2
        lda blk_gq,y                    ; mA: the grade * 2/3 (signed)
        sta mA
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx mA + 1
        lda spdl                        ; mB: the speed, units a frame (8.8)
        ldy spdh
        jsr x25
        lda t0
        sta mB
        lda t1
        sta mB + 1
        jsr mul16                       ; vr = mR + 1, mR + 2 (8.8, signed)
        lda air
        bne @fly
        sec                             ; on the road: vz - G - vr > 0?
        lda vz
        sbc #JUMP_G
        sta t0
        lda vz + 1
        sbc #0
        sta t1
        sec
        lda t0
        sbc mR + 1
        sta t2
        lda t1
        sbc mR + 2
        bmi @road
        ora t2
        beq @road
        lda #1                          ; off: flying from here
        sta air
        bne @fly
@road:  lda mR + 1                      ; with the road
        sta vz
        lda mR + 2
        sta vz + 1
        lda land_t
        beq :+
        dec land_t
:       rts
@fly:   sec                             ; vz -= G
        lda vz
        sbc #JUMP_G
        sta vz
        lda vz + 1
        sbc #0
        sta vz + 1
        sec                             ; lift += vz - vr
        lda vz
        sbc mR + 1
        sta t0
        lda vz + 1
        sbc mR + 2
        sta t1
        clc
        lda lift
        adc t0
        sta lift
        lda lift + 1
        adc t1
        sta lift + 1
        bmi @land
        lda air                         ; (frames in the air, to 255)
        cmp #255
        beq :+
        inc air
:       lda lift + 1                    ; high: no steering, nothing hit
        cmp #JUMP_HI
        bcc @r
        lda slide
        cmp #2
        bcs :+
        lda #2
        sta slide
:       lda hit_t
        cmp #2
        bcs @r
        lda #2
        sta hit_t
@r:     rts
@land:  lda #0
        sta lift
        sta lift + 1
        lda air
        ldx #0
        stx air
        cmp #JUMP_PTS
        bcs :+
        jmp @road
:       ldx #8                          ; a bump
        stx land_t
        cmp #JUMP_BIG
        bcs :+
        lda #0                          ; 100
        ldx #$01
        jsr sc_add
        jmp @road
:       sbc #JUMP_BIG                   ; BIG AIR: 1000, and 500 for each
        ldy #0                          ; JUMP_MORE frames more (AIR_MAX
@ten:   cmp #JUMP_MORE                  ; times at most)
        bcc @bcd
        sbc #JUMP_MORE
        iny
        cpy #AIR_MAX
        bne @ten
@bcd:   lda #$10                        ; (BCD hundreds: 10, + 5 a time)
        php
        sei                             ; (no IRQ in decimal mode)
        sed
@k:     dey
        bmi :+
        clc
        adc #$05
        bcc @k
:       plp
        sta t2
        tax
        lda #0
        jsr sc_add
        lda state
        cmp #ST_PLAY
        bne :+
        jsr air_say
:       jmp @road

.pushseg
.segment "HICODE"                       ; (WXCODE is full)
; BIG AIR's message, its points (t2: BCD hundreds) on it; a race: BIG AIR
; alone (no score there).
air_say:
        lda mp
        bne @plain
        ldy #15                         ; " BIG AIR  +1500 "
:       lda msg_airp,y
        sta msg_buf,y
        dey
        bpl :-
        lda t2
        lsr
        lsr
        lsr
        lsr
        ora #$30
        sta msg_buf + 11
        lda t2
        and #$0F
        ora #$30
        sta msg_buf + 12
        lda #<msg_buf
        ldx #>msg_buf
        jmp message
@plain: lda #<msg_air
        ldx #>msg_air
        jmp message
.popseg

; car_sprite: its y (t0) up by the height (1.5 lines a unit, 72 at most),
; a bump after landing; in the air the shadow (entry S_SHADOW, past the
; table's first page: through gp) on the road under it.  Returns y in A.
SHADO   = S_SHADOW * 8 - 256
.assert SHADO >= 0 && SHADO < 248, error, "the shadow's entry"
jump_y: lda spt
        sta gp
        ldx spt + 1
        inx
        stx gp + 1
        ldy #SHADO + 7
:       lda shadow_e - SHADO,y
        sta (gp),y
        dey
        cpy #SHADO
        bpl :-
        lda scr_h                       ; at the car's tyres (y past 255
        sec                             ; on PAL: its high bit too)
        sbc #12
        ldy #SHADO + VICX_S_YL
        sta (gp),y
        lda scr_h + 1
        sbc #0
        ora #VICX_S_ON
        ldx lift + 1
        cpx #2
        bcs :+
        lda #0                          ; (on the road: none)
:       ldy #SHADO + VICX_S_YH
        sta (gp),y
        lda lift + 1
        lsr
        clc
        adc lift + 1
        bcs :+
        cmp #72
        bcc :++
:       lda #72
:       sta t1
        lda t0
        sec
        sbc t1
        sta t0
        lda land_t
        and #2
        clc
        adc t0
        rts

; The keyboard's rows down in column A (0 bits), as 1 bits.  Uses X.
.ifdef RACER_QUIT
krow:   ldx q_t                         ; (test: RUN/STOP at steps 80, 120
        cpx #80                         ; and 160, Y at 200)
        beq @stop
        cpx #120
        beq @stop
        cpx #160
        beq @stop
        cpx #200
        bne @none
        cmp #$F7
        bne @none
        lda #$02
        rts
@stop:  cmp #$7F
        bne @none
        lda #$80
        rts
@none:  lda #0
        rts
.else
krow:   ldx #$FF
        stx $DC02
        sta $DC00
        lda $DC01
        ldx #0
        stx $DC02
        eor #$FF
        rts
.endif

; Each frame of driving (physics): nitro's pull while it burns (a bump
; ends it), else not past the top speed (eased back to it after a burn).
nos_lim:
        lda hit_t
        cmp #20
        bcc :+
        lda #0
        sta nos_t
:       lda nos_t
        beq @norm
        dec nos_t
        clc
        lda spdl
        adc #NOS_ACC
        sta spdl
        bcc :+
        inc spdh
:       lda spdh
        cmp #NOS_TOP
        bcc @ok
        lda #NOS_TOP
        bne @set
@norm:  lda spdh
        cmp #>MAXSPD
        bcc @ok
        sec
        lda spdl
        sbc #NOS_EASE
        sta spdl
        bcs :+
        dec spdh
:       lda #>MAXSPD
        cmp spdh
        bcc @ok
@set:   sta spdh
        lda #0
        sta spdl
@ok:    rts

; Each step (hud): text sprite 2, NOS and a star a charge, in a game
; (blinking while it burns); off in the demo.
nos_hud:
        ldy #2 * 8 + 7
:       lda txt_spr,y
        sta (spt),y
        dey
        cpy #2 * 8
        bcs :-
        lda state
        cmp #ST_DEMO
        beq @off
        ldy #S_PANEL * 8 + 7            ; the SCORE label: entry 7 (the
:       lda lbl_spr - S_PANEL * 8,y     ; panel's, off in a game; put back
        sta (spt),y                     ; with the menu)
        dey
        cpy #S_PANEL * 8
        bcs :-
        lda mp                          ; (a race: no score, the places count;
        beq @nr                         ; text sprite 6 the gap, after POS)
        lda #0
        ldy #S_PANEL * 8 + VICX_S_YH
        sta (spt),y
        ldy #6 * 8 + 3
:       lda gap_spr - 6 * 8,y
        sta (spt),y
        dey
        cpy #6 * 8
        bcs :-
@nr:       lda nos_t
        beq @txt
        lda frame_c
        and #4
        beq @txt
@off:   lda #0
        ldy #2 * 8 + VICX_S_YH
        sta (spt),y
@txt:   ldy #2
:       lda txt_nos,y
        sta HUDTXT + 16,y
        dey
        bpl :-
        ldy #0
@st:    lda #$20
        cpy nos_n
        bcs :+
        lda #$2A                        ; (*)
:       sta HUDTXT + 19,y
        iny
        cpy #NOS_MAX
        bcc @st
        rts
.segment "HICODE"

; The stage's colours (sstage), from PAL.
pal_stage:
        XRAM_TO_VRAM PAL, VICX_PALETTE + 16 * 4, 96 * 4
        ldx sstage
        beq pal_r
        VICX_P0_SET VICX_DMADESC + 2, VICX_STEP_1       ; descriptor 0's source
        lda pal_sl,x
        sta VICX_P0_DATA
        lda pal_sm,x
        sta VICX_P0_DATA
        lda pal_sh,x
        sta VICX_P0_DATA
        lda #0
        jsr dma_go
        DMA_WAIT
pal_r:  rts


; The text this step (time, stage, speed, score), then at most ten
; changed characters blitted.
hud:    jsr nos_hud                     ; (nitro's charges)
        lda state                       ; TIME nn, or the demo's title
        cmp #ST_DEMO
        bne @time
        jsr menu_draw                   ; the menu's lines, on the panel
        jsr hint_upd                    ; and the hint under it
        jmp @chars
@time:  lda mp                          ; (a race: LAP, POS and the gap)
        beq :+
        jsr mp_hud
        jmp @speed
:       jsr hud_tv                      ; (the clock)
        jsr two
        stx HUDTXT + 5
        sta HUDTXT + 6
        ldy #4
:       lda txt_time,y
        sta HUDTXT,y
        dey
        bpl :-
        lda #$20
        sta HUDTXT + 7
@stage: lda frame_c                     ; the speed one step, the rest the next
        lsr
        bcc :+
        jmp @speed
:       ldy #5                          ; STAGE n
:       lda txt_stage,y
        sta HUDTXT + 8,y
        dey
        bpl :-
        jsr hud_sv                      ; (the stage, or in a race the place - 1)
        clc
        adc #$31
        sta HUDTXT + 14
        jmp @chars
@speed: ; nnn KMH: speed * 10 / 256
        lda spdh
        sta mA
        lda #0
        sta mA + 1
        lda #10
        sta mB
        lda #0
        sta mB + 1
        jsr mul16
        lda spdl                        ; + the fraction's tenths
        lsr
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc mR                          ; (a rough third digit)
        sta t0
        lda mR + 1
        adc #0
        sta t1
        ldx #0                          ; hundreds
:       lda t0
        sec
        sbc #100
        tay
        lda t1
        sbc #0
        bcc :+
        sta t1
        sty t0
        inx
        bne :-
:       txa
        ora #$30
        sta HUDTXT + 24
        lda t0
        jsr two
        stx HUDTXT + 25
        sta HUDTXT + 26
        ldy #3
:       lda txt_kmh,y
        sta HUDTXT + 27,y
        dey
        bpl :-
        jsr sc_hud                      ; the score: six digits
@chars: ; changed characters: 16 places a step, at most four blits (all
        ; places and 16 blits for a few steps after the layout changed)
        ldy #16
        lda #4
        ldx hfast
        beq :+
        dec hfast
        ldy #NTEXT * 8
        lda #16
:       sta t3
        ldx hp
@ch:    lda HUDTXT,x
        cmp HUDSHN,x
        beq :+
        sta HUDSHN,x
        stx hp
        sty t2
        jsr blit_at
        ldx hp
        ldy t2
        dec t3
        beq @stop
:       inx
        cpx #NTEXT * 8
        bcc :+
        ldx #0
:       dey
        bne @ch
@stop:  stx hp
        rts

; A (0-99) as two digits: X tens, A ones (screen codes).
two:    ldx #$30
:       cmp #10
        bcc :+
        sbc #10
        inx
        bne :-
:       ora #$30
        rts

; Blit character A to text place X (sprite X / 8, column X & 7).
blit_at:
        and #$3F
        pha
        txa                             ; HUD_V + (X / 8) * 512 + (X & 7) * 8
        and #7
        asl
        asl
        asl
        sta tdst
        txa
        lsr
        lsr
        lsr
        asl
        clc
        adc #>HUD_V
        sta tdst + 1
        pla
        ; falls into blit_g

; Blit glyph A (0-63) to tdst (in HUD_V's 64 KB): descriptor 2.
blit_g: pha
        DMA_WAIT
        VICX_P0_SET VICX_DMADESC + 2 * 32 + VICX_D_SRC, VICX_STEP_1
        pla
        pha
        and #3                          ; FONT_V + 64 * glyph
        tax
        lda quarter,x
        sta VICX_P0_DATA
        pla
        lsr
        lsr
        clc
        adc #>FONT_V
        sta VICX_P0_DATA
        lda #^FONT_V
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        lda tdst
        sta VICX_P0_DATA
        lda tdst + 1
        sta VICX_P0_DATA
        lda #^HUD_V
        sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        lda #2
        jmp dma_go

; Glyph t2 (screen code 1-63) into the font through port 0 (at its place,
; step 1): letters HUD_FG on HUD_BG, the space a gap.
glyph:  lda #0
        sta t0                          ; row
@row:   lda t2                          ; CHARS + code * 8 + row
        asl
        asl
        asl
        ora t0
        sta gp
        lda t2
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc #>CHARS
        sta gp + 1
        ldy #0
        lda (gp),y
        sta t1
        ldx #8
@bit:   asl t1
        lda #HUD_BG
        bcc :+
        lda #HUD_FG
:       ldy t2
        cpy #$20
        bne :+
        lda #0
:       sta VICX_P0_DATA
        dex
        bne @bit
        inc t0
        lda t0
        cmp #8
        bne @row
        rts

.rodata

quarter: .byte 0, 64, 128, 192
lane_lo: .byte <-LANE, 0, <LANE, <370       ; (and the grass, for a test)
hz_drift: .byte <-10, 10                    ; a slide's sideways speed
wx_stage: .byte 1, 0, 2, 1                  ; weather by stage: 1 rain, 2 snow
wx_chance: .byte 90, 0, 192, 154            ; its chance in 256 (35%, -, 75%, 60%)
wx_kind0: .byte 0, 3                        ; wn_tab: rain's from 0, snow's from 3
wn_tab:   .byte 12, 20, 32, 10, 18, 28      ; drops, rain then snow by level,
          .byte 24, 40, 64, 20, 36, 56      ; 16 a line; 32 a line
rspd4:    .byte 8, 9, 10, 11                ; rain's fall a frame
rpat4:    .byte <(P_WX + 0), <(P_WX + 8), <(P_WX + 16), <(P_WX + 24)
sspd4:    .byte 1, 1, 2, 2                  ; snow's
grip_st:  .byte STVSTEP, STVSTEP, 1         ; the steering's step: dry, rain, snow
grip_br:  .byte 90, 60, 45                  ; the brakes
push_sh:  .byte 2, 1                        ; the curve's extra: cent >> this
swt:                                        ; snow's sway, a sine of 64, +-6
          .byte <0, <1, <1, <2, <2, <3, <3, <4
          .byte <4, <5, <5, <5, <6, <6, <6, <6
          .byte <6, <6, <6, <6, <6, <5, <5, <5
          .byte <4, <4, <3, <3, <2, <2, <1, <1
          .byte <0, <-1, <-1, <-2, <-2, <-3, <-3, <-4
          .byte <-4, <-5, <-5, <-5, <-6, <-6, <-6, <-6
          .byte <-6, <-6, <-6, <-6, <-6, <-5, <-5, <-5
          .byte <-4, <-4, <-3, <-3, <-2, <-2, <-1, <-1
spat4:    .byte <(P_WX + 32), <(P_WX + 36), <(P_WX + 40), <(P_WX + 44)
lane_hi: .byte >-LANE, 0, >LANE, >370
buf_exl: .byte >EXL0, >EXL1
buf_exh: .byte >EXH0, >EXH1
buf_eyl: .byte >EYL0, >EYL1
buf_spr: .byte >SPRTAB0, >SPRTAB1
; the car's pictures: straight, left, right (the right is the left
; mirrored), a spin's frame, a spin's frame mirrored
car_p0:  .byte <P_CAR0, <P_CARL, <P_CARR, <P_CARL, <P_CARR
car_p1:  .byte <P_CAR0, <P_CARR, <P_CARL, <P_CARR, <P_CARL
car_xh0: .byte VICX_SW_64 | VICX_SH_64, VICX_SW_64 | VICX_SH_64, VICX_SW_64 | VICX_SH_64 | VICX_S_FLIPX
         .byte VICX_SW_64 | VICX_SH_64, VICX_SW_64 | VICX_SH_64 | VICX_S_FLIPX
car_xh1: .byte VICX_SW_64 | VICX_SH_64 | VICX_S_FLIPX, VICX_SW_64 | VICX_SH_64, VICX_SW_64 | VICX_SH_64 | VICX_S_FLIPX
         .byte VICX_SW_64 | VICX_SH_64, VICX_SW_64 | VICX_SH_64 | VICX_S_FLIPX
; a spin's turn by its frame count (crash, 50 down to 0): two turns, slowing
spin_k:  .byte 0, 0, 0, 0, 0, 0, 0, 15, 15, 15, 15, 14, 14, 14, 13, 13, 13, 12, 12, 11, 11
         .byte 10, 10, 9, 9, 8, 7, 7, 6, 5, 4, 4, 3, 2, 1, 0, 15, 14, 14, 13, 12, 10, 9, 8
         .byte 7, 6, 5, 4, 3, 1, 0
; where spin_req's copy comes from (1-8: SPIN's frames; 9: CAR's turning
; pictures), XRAM bits 8-15 and 16-23 (the assets are page aligned)
spin_sm: .repeat 8, I
         .byte >(SPIN + I * 4096)
         .endrepeat
         .byte >(CAR + 2048)
spin_sh: .repeat 8, I
         .byte ^(SPIN + I * 4096)
         .endrepeat
         .byte ^(CAR + 2048)
.assert <OBJ_V = 0 .and >OBJ_V = 0, error, "object slots: OBJ_V on a 64 KB boundary"
.assert >P_CAR0 = >P_CARR, error, "the car's patterns cross a page of pattern numbers"

; the text sprites: x, xh, y, yh, pattern, attr, hits
.macro TSPR xx, yy, n
        .byte <(xx), (>(xx) & 3) | VICX_SW_64 | VICX_SH_8, yy, VICX_S_ON
        .word (HUD_V + (n) * 512) / 32
        .byte VICX_S_8BIT, 0
.endmacro
txt_spr:
        TSPR 8, 6, 0                    ; TIME
        TSPR 160, 6, 1                  ; STAGE
        TSPR 160, 22, 2                 ; NOS (nos_hud)
        TSPR 8, 22, 3                   ; KMH
        TSPR 64, 70, 4                  ; the message, double width
        TSPR 192, 70, 5
        TSPR 312, 22, 6                 ; score

txt_time:  SCR "TIME "                 ; (a race: LAP, POS; mp_new, mp_off)
txt_stage: SCR "STAGE "
txt_title: SCR " X-RACER"
txt_kmh:   SCR " KMH"
pal_sl:     .byte <PAL, <(PAL + 960), <(PAL + 2 * 960), <(PAL + 3 * 960)
pal_sm:     .byte >PAL, >(PAL + 960), >(PAL + 2 * 960), >(PAL + 3 * 960)
pal_sh:     .byte ^PAL, ^(PAL + 960), ^(PAL + 2 * 960), ^(PAL + 3 * 960)
; the menu's lines (menu_draw), 16 characters each
mtpl:       SCR " START GAME     "
            SCR " MULTIPLAYER    "
            SCR " OPTIONS        "
            SCR " INFORMATION    "
            SCR " NAME           "
mtpl2:      SCR " MUSIC          "               ; (the options)
            SCR " TURBO          "
            SCR " VOLUME         "
            SCR " GHOST          "
            SCR " BACK           "
mmax:       .byte 4, 4, 0, 2, 0         ; the last line: main, options, the
                                        ; lobby, MULTIPLAYER's, the scores

song_name:  SCR "X-RACERSUNSET RUSH   COAST  NIGHT  MIRAGE NEON   STORM  VICTORYNONE   "
txt_tv:     SCR "MANUAL OFF    ON     "
; where each line starts on the panel (32, 48 + 16 * line): its pattern
; and row; where each column is: its pattern (of three across) and byte
ml_l:       .byte <(PANEL_V + 48 * 32), <(PANEL_V + 3 * 2048), <(PANEL_V + 3 * 2048 + 16 * 32), <(PANEL_V + 3 * 2048 + 32 * 32), <(PANEL_V + 3 * 2048 + 48 * 32)
ml_m:       .byte >(PANEL_V + 48 * 32), >(PANEL_V + 3 * 2048), >(PANEL_V + 3 * 2048 + 16 * 32), >(PANEL_V + 3 * 2048 + 32 * 32), >(PANEL_V + 3 * 2048 + 48 * 32)
ml_h:       .byte ^(PANEL_V + 48 * 32), ^(PANEL_V + 3 * 2048), ^(PANEL_V + 3 * 2048 + 16 * 32), ^(PANEL_V + 3 * 2048 + 32 * 32), ^(PANEL_V + 3 * 2048 + 48 * 32)
; an INFORMATION page's lines and columns on the panel (from (8, 8)): line
; l at row 8 + 8 l of the top or bottom patterns, column c in pattern
; (1 + c) / 8 at byte ((1 + c) & 7) * 4; each page's place in INFO
il_l:
  .repeat 14, L
        .byte <(PANEL_V + ((1 + L) / 8) * 3 * 2048 + ((1 + L) .mod 8) * 8 * 32)
  .endrepeat
il_m:
  .repeat 14, L
        .byte >(PANEL_V + ((1 + L) / 8) * 3 * 2048 + ((1 + L) .mod 8) * 8 * 32)
  .endrepeat
il_h:
  .repeat 14, L
        .byte ^(PANEL_V + ((1 + L) / 8) * 3 * 2048 + ((1 + L) .mod 8) * 8 * 32)
  .endrepeat
ic_l:
  .repeat 22, C
        .byte <(((1 + C) / 8) * 2048 + ((1 + C) .mod 8) * 4)
  .endrepeat
ic_m:
  .repeat 22, C
        .byte >(((1 + C) / 8) * 2048 + ((1 + C) .mod 8) * 4)
  .endrepeat
pg_l:
  .repeat NPAGES, P
        .byte <(P * INFO_PAGE)
  .endrepeat
pg_m:
  .repeat NPAGES, P
        .byte >(P * INFO_PAGE)
  .endrepeat
; the hint bar under the panel: four 64x32 pieces at (64, 172) (bank 7;
; off but on the INFORMATION pages)
bar_spr:
  .repeat 4, K
        .byte <(64 + 64 * K), ((64 + 64 * K) >> 8) | VICX_SW_64 | VICX_SH_32, 172, 0
        .word P_BAR + K * 32
        .byte 7, 0
  .endrepeat
mc_l:
  .repeat 16, C
        .byte <(((4 + C) / 8) * 2048 + ((4 + C) .mod 8) * 4)
  .endrepeat
mc_m:
  .repeat 16, C
        .byte >(((4 + C) / 8) * 2048 + ((4 + C) .mod 8) * 4)
  .endrepeat
; the 4-bit font: two pixels (bits 7-6 of a row) as a byte, white (15) on
; the panel's ground (2)
f4pair:     .byte $22, $2F, $F2, $FF
; the four text sprites the menu hides (0, 1, 3, 6)
lay_e:      .byte 0 * 8, 1 * 8, 3 * 8, 6 * 8
; the music's volume: vtab[volume * 16 + n] = n * volume / 9
vtab:
  .repeat 10, V
    .repeat 16, N
      .byte (N * V + 4) / 9
    .endrepeat
  .endrepeat
; the panel, 192x128 at (96, 40): six patterns, the top row then the
; bottom (bank 7, 4-bit, hits nothing, off)
.macro PANEL_SP xx, yy, pat, fl
        .byte <(xx), (>(xx) & 3) | VICX_SW_64 | VICX_SH_64 | (fl), yy, 0
        .word pat
        .byte 7, 0
.endmacro
panel_tab:
        PANEL_SP 96, 40, P_PANEL, 0
        PANEL_SP 160, 40, P_PANEL + 64, 0
        PANEL_SP 224, 40, P_PANEL + 128, 0
        PANEL_SP 96, 104, P_PANEL + 192, 0
        PANEL_SP 160, 104, P_PANEL + 256, 0
        PANEL_SP 224, 104, P_PANEL + 320, 0
msg_go:    SCR "    GO  GO  GO  "
msg_cpb:   SCR " CHECKPOINT +nn "
msg_over:  SCR "    TIME  UP    "
msg_best:  SCR " NEW BEST SCORE "
msg_air:   SCR "    BIG  AIR    "
msg_airp:  SCR " BIG AIR  +1000 "      ; (the thousands at 11, hundreds 12)
gap_spr:   .byte <208, VICX_SW_64 | VICX_SH_8, 6, VICX_S_ON
shadow_e:  .byte <128, (>128 & 3) | VICX_SW_64 | VICX_SH_8, 0, VICX_S_ON
           .word P_SHADOW
           .byte VICX_S_8BIT | VICX_S_DOUBLE, 0
txt_score: SCR "   SCORE"
lbl_spr:   .byte <312, (>312 & 3) | VICX_SW_64 | VICX_SH_8, 6, VICX_S_ON
           .word P_LBL
           .byte VICX_S_8BIT, 0
msg_nos:   SCR "     NITRO      "
msg_quit:  SCR "QUIT GAME?  Y/N "
txt_nos:   SCR "NOS"
; the traffic's types (racer.s rival): 2 trucks, 3 slow cars, 3 fast
rk_kind:   .byte OT_TRUCK, OT_TRUCK, OT_CAR, OT_CAR, OT_CAR, OT_CAR, OT_CAR, OT_CAR
rk_spd:    .byte 6, 6, 10, 10, 10, 15, 15, 15  ; units a frame (+ 0-3)
msg_nospr:
        .byte "VIC-X BUILD: TOO FEW SPRITE ENTRIES.", 0

.bss
has_math:   .res 1
ctrl_x8:    .res 1
ctrl_sky:   .res 1
ctrl_road:  .res 1
scr_h:      .res 2              ; the window's height
rtop:       .res 1              ; the raster line of its top
ra_line:    .res 1              ; IRQ A's line (low byte)
ra_d011:    .res 1              ; and $D011 for it
fld:        .res 1              ; no X8: badlines kept out of the road
d11hi:      .res 1              ; $80 once the road's lines pass 255
late:       .res 1              ; PAL: IRQ A below the window
fps_sec:    .res 1              ; frames a second
eh:         .res 1              ; lines an entry
e_steps:    .res 1
nemax:      .res 1              ; entries at most
nent:       .res 1              ; entries this step
bufw:       .res 1              ; the buffer being written
ready:      .res 1              ; a step waits for IRQ A
lastf:      .res 1              ; fcount when this step started
fcount:     .res 1              ; frames (IRQ A)
p_was:      .res 1              ; P down last look (2)
minf:       .res 1              ; frames a step at least
p_buf:      .res 1              ; for IRQ A
p_n:        .res 1
p_eh:       .res 1
p_line:     .res 1
p_trig:     .res 1
p_skyx:     .res 2              ; (then p_skyy: copied as four)
p_skyy:     .res 2
a_n:        .res 1              ; the road IRQs'
a_eh:       .res 1
a_line:     .res 1
a_trig:     .res 1
a_skyx:     .res 2
a_skyy:     .res 2
a_top:      .res 3              ; the top entry's scroll
p_top:      .res 3
mf:         .res 2              ; the music's frame
mbuf:       .res 25             ; its SID registers, from XRAM
RBH:        .res NREG           ; the regions
RBL:        .res NREG
RKL:        .res NREG
RKH:        .res NREG
RL:         .res NREG
plat15:     .res 2
debt:       .res 2              ; regions: lines the road is below the last seen, 8.8
hid_hi:     .res 1              ; compute: the nearest hidden rows, hid_lo up to this
hid_lo:     .res 1
skyv:       .res 2              ; the sky's scroll Y
blk:        .res 1
skyx:       .res 3              ; the sky's scroll X, 16.8
fade_t:     .res 1
fade_s:     .res 1
state:      .res 1
state_t:    .res 1
spin_ld:    .res 1              ; the spin's frame in P_CARL/P_CARR (0: the turning pictures)
spin_req:   .res 1              ; a copy for the IRQ to start: 1-8 a frame, 9 the turning pictures
dma_d:      .res 1              ; dma_go's descriptor
msel:       .res 1              ; the menu's line, 0-4
mopt:       .res 1              ; 1: the options' lines
opt_gh:     .res 1              ; GHOST: 1 on (off at the start)
mprev:      .res 1              ; the stick last step (the menu)
sstage:     .res 1              ; the stage a game starts at, 0-3
volume:     .res 1              ; the music's volume, 0-9
volx16:     .res 1              ; volume * 16
mtmp:       .res 1              ; (music, IRQ)
tmode:      .res 1              ; turbo: 0 none, 1 $D031, 2 $D030
msong:      .res 1              ; the song, 0 to NSONGS - 1; NSONGS: none
sbase_l:    .res 1              ; its start in XRAM
sbase_m:    .res 1
sbase_h:    .res 1              ; and 16-23
spages:     .res 1              ; its length, 8 KB pages
tspeed:     .res 1              ; $D031 for turbo on
turbo:      .res 1              ; 1: on
hfast:      .res 1              ; steps of quick text redrawing left
wkind:      .res 1              ; the weather: 0 none, 1 rain, 2 snow
wcnt:       .res 1
wlevel:     .res 1              ; 0 light, 1 medium, 2 heavy
lflash:     .res 1              ; steps of lightning left
pxl:        .res NDROP          ; the drops: x
pxh:        .res NDROP
pyl:        .res NDROP          ; y + 32
pyh:        .res NDROP
psp:        .res NDROP          ; fall a frame
ppt:        .res NDROP          ; pattern (its low byte)
dmax:       .res 1              ; drops the chip has entries for
wn:         .res 1              ; drops on this step
sprline:    .res 1              ; CAP_SPRLINE
spr_len:    .res 2              ; the table's bytes sent
wsize:      .res 1              ; the drops' size bits
wattr:      .res 1              ; and attributes
wysave:     .res 1
wtmp:       .res 1
pph:        .res NDROP          ; snow's sway phase
pfl:        .res NDROP          ; flip
wdxl:       .res 1              ; a drop's x as shown
wdxh:       .res 1
gstep:      .res 1              ; the grip: the steering's step
gstepn:     .res 1              ; (and minus it)
gbrake:     .res 1              ; the brakes
gpush:      .res 1              ; the curve's extra push (0 none)
wpl:        .res 2
vseed:      .res 2              ; the weather's dice
bolt_x:     .res 1              ; the bolt: x - 40
bolt_f:     .res 1              ; and its flip
haz_z:      .res 3              ; where the next hazard lies
onmax:      .res 1              ; objects in use: OMENU behind the menu, else NOBJ
panel_ok:   .res 1              ; the panel is in its slots
mdirty:     .res 1              ; the menu's lines to be drawn again
nedit:      .res 1              ; the name being typed (NAME)
uwait:      .res 1              ; uci_do's wait
rq_t:       .res 1              ; relay_ask: the reply's type
rq_n:       .res 1              ; and its tries
hs_top:     .res 1              ; the scores: the first shown
hs_n:       .res 1              ; how many ($FF: no relay)
hs_l:       .res 1              ; the line being drawn
hrow:       .res 18             ; the row being drawn
nold:       .res 8              ; the name before typing
idone:      .res 1              ; VICX.ID read
fopen:      .res 2              ; f_open: the open command
rl_s:       .res 1              ; rly_parse: the host's start,
rl_n:       .res 1              ; its length,
rl_p:       .res 2              ; the port,
rl_q:       .res 2              ; the port * 2
nmsg:       .res 1              ; the relay's answer on the NAME line (NM_)
nmsg_t:     .res 1              ; and its time
inroad:     .res 1              ; the road's IRQs running (irq_first-ie_last)
njoy:       .res 1              ; the stick for the next INPUT (ticks)
nread:      .res 1              ; a READ's reply in rbuf, to be handled
nsgo:       .res 1              ; START came (on_start): cars nsa, this nsx
nsa:        .res 1
nsx:        .res 1
kprev:      .res 1              ; the key down last step (key_get)
minfo:      .res 1              ; 1: the INFORMATION pages show
ipage:      .res 1              ; their page
hshown:     .res 1              ; the hint on the bar ($FF: none yet)
gcode:      .res 1              ; g4blit: the glyph
gd_l:       .res 1              ; and where to (VRAM)
gd_m:       .res 1
gd_h:       .res 1
gfix:       .res 1              ; descriptor 0 set up for glyphs this batch
gsave:      .res 1
xs_l:       .res 1              ; xfetch: from (XRAM)
xs_m:       .res 1
xs_h:       .res 1
ii:         .res 1              ; info_page: the character, line, column
iip:        .res 1
il:         .res 1
ic:         .res 1
hits:       .res 1              ; (for the tests)
stk:        .res 1
fire_prev:  .res 1
msg_t:      .res 1
best:       .res 3              ; the best since power-on
tgt:        .res 2
tlane:      .res 1
room:       .res 3
frame_c:    .res 1
scen_z:     .res 3              ; the next roadside place
scen_si:    .res 1              ; its segment
nvis:       .res 1
lastn:      .res 1
order:      .res NOBJ           ; last step's list, nearest first
o_in:       .res NOBJ
onv:        .res 2              ; objects shown in each buffer's table
nload:      .res 1
vis:        .res NOBJ
ent_obj:    .res NOBJ           ; the object at each entry, as last sent
cxl:        .res 1
osz:        .res 1
cxh:        .res 1
o_yb:       .res 2
o_act:      .res NOBJ
o_kind:     .res NOBJ
o_bank:     .res NOBJ
o_flip:     .res NOBJ
o_zf:       .res NOBJ
o_z0:       .res NOBJ
o_z1:       .res NOBJ
o_z2:       .res NOBJ
o_latl:     .res NOBJ
o_lath:     .res NOBJ
o_spdl:     .res NOBJ
o_spdh:     .res NOBJ
o_size:     .res NOBJ
o_buf:      .res NOBJ
o_lk:       .res NOBJ           ; the kind its picture is (o_size: the size)
e_xl:       .res 1              ; ent_get: a picture's entry
e_xm:       .res 1
e_xh:       .res 1
e_code:     .res 1
e_w:        .res 1
e_h:        .res 1
e_ll:       .res 1
e_lh:       .res 1
e_dbl:      .res 1
o_rel0:     .res NOBJ
o_rel1:     .res NOBJ
o_xl:       .res NOBJ
o_xh:       .res NOBJ
o_yl:       .res NOBJ
o_yh:       .res NOBJ
o_code:     .res NOBJ
o_pl:       .res NOBJ
o_ph:       .res NOBJ
o_grp:      .res NOBJ
o_hits:     .res NOBJ
o_vis:      .res NOBJ           ; shown last step
o_rr:       .res NOBJ           ; its depth row then
r_ln:       .res NRIV           ; the traffic: the lane (0-2; moving: to)
r_mv:       .res NRIV           ; moving across: units a frame (0: not)
r_lc:       .res NRIV           ; frames to a lane change (0: never)
s_was:      .res 1              ; RUN/STOP as last step
tacc:       .res 1              ; ticks: 50 a frame, a tick each fps_sec
gt:         .res 2              ; ticks of this game
rec_n:      .res 2              ; the recording: places so far
rec_bh:     .res 1              ; its buffer (high byte)
gh_on:      .res 1              ; 1: the ghost drives (GH)
gh_n:       .res 2              ; the ghost: its places (0: none)
gh_bh:      .res 1              ; its buffer
gh_st:      .res 1              ; the stage its game started at
gh_sd:      .res 1              ; its game's dice (seed)
rec_sd:     .res 1              ; this game's
sc_x:       .res 1
qmode:      .res 1              ; 1: QUIT GAME? asks, the game frozen
mp:         .res 1              ; 1: a race of 2-4 players
; one car's state (in a race: swapped with cars, its record; swap_in)
car_v:
si:         .res 1
cent:       .res 2
stv:        .res 1
stage:      .res 1
crash:      .res 1
spin_dir:   .res 1
slide:      .res 1
hit_t:      .res 1
nos_n:      .res 1
nos_t:      .res 1
tap_t:      .res 1
f_was:      .res 1
n_was:      .res 1
air:        .res 1
lift:       .res 2
vz:         .res 2
land_t:     .res 1
score:      .res 3
sc_b:       .res 1
cp_n:       .res 1
tsec:       .res 1
tfr:        .res 1
car_e:
CVZ     = 9                     ; a record: the zero page's car bytes (mzp),
CVN     = CVZ + car_e - car_v       ; then car_v-car_e
.assert MAXCAR * CVN <= 256, error, "a car's record is too long"
cars:       .res MAXCAR * CVN   ; the race's cars
ncars:      .res 1              ; cars in the race
lcar:       .res 1              ; this machine's
mcur:       .res 1              ; the car in play (mp_tick)
ljoy:       .res 1              ; this machine's stick, this step
minp:       .res MAXCAR         ; each car's stick this tick
fin:        .res MAXCAR         ; its place at the line (0: racing)
mbt:        .res MAXCAR         ; a network race: its stick asked for the bot
cbank:      .res 1              ; this machine's car's colours (7 alone)
mk:         .res 1              ; (the race's code's)
msw:        .res 1              ; (swap_in, swap_out)
sumv:       .res 1              ; (test: RACER_SUM's checksum)
nst:        .res 1              ; the network: 0 none, NET_LOBBY, NET_RACE
handle:     .res 1              ; the socket
handle_ok:  .res 1              ; 1: open
ns:         .res 1              ; the command in flight (NS_)
nfs:        .res 1              ; frames since the last send
rtog:       .res 1              ; RESULT and INPUT in turn
rlen:       .res 1              ; the reply's length
held:       .res 2              ; the first step not held
played:     .res 2              ; steps played
playing:    .res 1              ; 1: past the start's delay
delay:      .res 1              ; steps held back (the relay's)
sumc:       .res 1              ; steps to the next checksum
sum_step:   .res 2              ; the checksum's step ($FFFF none)
sum_val:    .res 2              ; (after sum_step: sent together)
nacc:       .res 1              ; net_ticks: 50 a frame, a tick each fps_sec
mtk:        .res 1              ; a step's tick: 1 the first
tx:         .res 2
mk2:        .res 1
mk3:        .res 1
wst:        .res 16             ; the last WRITE's
nwf:        .res 1              ; net_wait: frames, and the seconds, since
nws:        .res 1              ; the relay last spoke (in the lobby)
pw:         .res 2              ; lob_relay: the port, being printed
pt:         .res 1
pz:         .res 1              ; (a digit put)
mrc:        .res 1              ; mp_rv: the car,
mrn:        .res 1              ; the cars someone drives
mslot:      .res 1
mpl:        .res 1
pcar:       .res 1              ; mp_place's car
pqc:        .res 1              ; mp_pts: the car,
pqp:        .res 1              ; its place,
pqs:        .res 1              ; its points,
pqy:        .res 1              ; the car it is compared with
rsx:        .res 1              ; (send_result's)
hs_z:       .res 1              ; (hs_pts': a digit seen)
mlo:        .res 1
mbp:        .res 1
mbq:        .res 1
mdz:        .res 2
mdl:        .res 2
finc:       .res 1              ; cars finished
fint:       .res 2              ; ticks since the first did
mlead:      .res 1              ; the leader's record (x CVN)
mtrail:     .res 1              ; the last car's
gap:        .res 3              ; mp_hud: the gap (z)
rwk:        .res 4              ; a race's weather by stage (mp_wx): kind,
rwl:        .res 4              ; and level
mpz:        .res 3              ; (a place, for the world's tick)
cp_b:       .res 1              ; the time this one gives
msg_buf:    .res 16             ; a message made up (CHECKPOINT +nn)
.ifdef RACER_QUIT
q_t:        .res 1
.endif
.if .defined(RACER_SPIN)
dbg_n:      .res 2
.endif
.ifdef RACER_TURBO
tstep:      .res 2
tph:        .res 1
.endif
.if .defined(RACER_PROF) .or .defined(RACER_STEP)
prof_n:     .res 2
prof_t:     .res 2
prof_s:     .res 3
.endif
