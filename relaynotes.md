# Relay notes: protocol version 4 (the address check)

From the relay repo (github.com/NebulaSleuth/Relay, `docs/relay.md`
section 6.13), 2026-12-12. What X-Racer has to change to speak version 4.
Until then nothing breaks: the relay still serves version 3. The relay's
operator will turn on `--v4-only` once X-Racer and Arena ship version 4,
and from then on a version 3 HELLO, REGISTER, RENAME or QUERY gets
REFUSED 2.

## Why

UDP's sender address can be forged. With version 3, a request sent
"from" someone else made the relay answer them with more than was sent
(a 14-byte QUERY drew a 203-byte PAGE; a HELLO drew a LOBBY every half
second), and could register or rename names or join lobbies in their
name. In version 4 the relay first checks that the sender really is at
its address: it answers a new sender with a short CHALLENGE holding a
cookie, and serves the request only when it comes back with that cookie.

## What changed on the wire

Every request that starts something gets an 8-byte COOKIE at its end
(`$00`s when there is none yet):

| Message | Version 3 (bytes, with the type) | Version 4 |
|---------|-----------------------------------|-----------|
| `H` HELLO | `H`, 3, GAME, NAME, GROUP, token: 26 | `H`, **4**, GAME, NAME, GROUP, token, **COOKIE**: 34 |
| `N` REGISTER | `N`, NAME: 9 | `N`, NAME, **COOKIE**: 17 |
| `N` RENAME | `N`, new NAME, old NAME, token: 25 | `N`, new NAME, old NAME, token, **COOKIE**: 33 |
| `Q` QUERY | `Q`, GAME, page, NAME: 14 | `Q`, GAME, page, NAME, **COOKIE**: 22 |

REGISTER and QUERY have no version byte: the relay tells the versions
apart by length, so the COOKIE field must always be there in version 4,
even as `$00`s.

New from the relay: **`C` CHALLENGE, COOKIE (8): 9 bytes.**

Everything else is as in version 3: INPUT, RESULT, BYE, WELCOME (now
with version 4 in its version byte), LOBBY, START, STEPS, DESYNC, END,
REFUSED, KEY, PAGE.

## The rule

1. Keep one 8-byte cookie in RAM, `$00`s at start (no need to save it in
   VICX.ID: it lasts one to two minutes).
2. Put it in the COOKIE field of every HELLO, REGISTER, RENAME and QUERY.
3. Whenever a `C` comes (at any time before START: joining a lobby, after
   a race, registering or renaming a name, asking for a page), copy its 8
   bytes (`rbuf + 3` to `rbuf + 10`, after the 2 length bytes and the `C`)
   into the cookie, and send the request again with it at once.

A CHALLENGE is the normal answer to the first request of a session, and
again after a minute or two, or after the relay restarted. It is never
an error. A player in a lobby or a race is not challenged (its HELLOs and
INPUTs go through). Expect at most one `C` per request; if a second one
comes, take that cookie too and go on as before.

## Where, in X-Racer's source (`src/racer.s`)

- **First, `cbuf`** (line 177: `cbuf = $ABC0 ; a command (32)`). It is
  too small for version 4 and would overflow into `sbuf` silently: a
  command is 4 bytes of UCI header and the message, so a version 4 HELLO
  takes 38 bytes and a RENAME 37. Give `cbuf` 40 bytes or more, for
  example `cbuf = $ABC0` (40) and `sbuf = $ABE8` (16, to `$ABF7`), after
  checking that nothing else uses `$ABE8`-`$ABFF`.

- **`hello:`** (about line 8145): version 3 → 4, and 8 bytes for the
  cookie after the token:

  ```
  hello:   .byte "H", 4, "RACR"           ; version 4: GAME, NAME, GROUP, token, COOKIE
           PADSTR RACER_NAME, 8
           PADSTR RACER_GROUP, 4
           RACER_TOKEN
  hello_cookie:
           .res 8, 0                      ; the latest CHALLENGE's cookie
  HELLO_LEN = * - hello                   ; 34
  ```

  `HELLO_NAME` (`hello + 6`) and `HELLO_TOK` (`hello + 18`) stay where
  they are. `send_hello` needs no change: it sends `HELLO_LEN` bytes.

- **`on_read`** (about line 7727), the lobby's dispatch (`L`, `S`, `R`):
  add `C`, keeping the cookie and making the next HELLO go out at once:

  ```
  :       cmp #'C'                        ; CHALLENGE: the address check
          bne :+
          ldx #7
  @c:     lda rbuf + 3,x
          sta hello_cookie,x
          dex
          bpl @c
          lda #25                         ; the HELLO again, at once
          sta nfs
          rts
  ```

- **`relay_ask`** (about line 6478) sends `cbuf` and waits for the
  answer letter in `rq_t`. Two changes:
  - At `@send`, before the WRITE, copy `hello_cookie` into the message's
    last 8 bytes. With `cbuf` = 3 + the message's length, they start at
    `cbuf + cbuf - 7`:

    ```
    @send:  lda cbuf                        ; the cookie: the message's last 8 bytes
            sec
            sbc #7
            tay
            ldx #0
    @ck:    lda hello_cookie,x
            sta cbuf,y
            iny
            inx
            cpx #8
            bne @ck
            lda #NET_T                      ; (then as before)
    ```

  - Where it compares `rbuf + 2` with `rq_t`, take a `C` first: copy
    `rbuf + 3`..`rbuf + 10` into `hello_cookie` and `jmp @send` (the cookie
    goes in on the way). A CHALLENGE should not count down `rq_n` as a
    failed read.

- **The lengths the callers pass** (each is 3 + the message's length):
  - REGISTER (`id_reg`'s callers, about line 6404): `3 + 9` → `3 + 17`.
  - RENAME (about line 6413): `3 + 25` → `3 + 33`. Also the check that
    tells a RENAME from a REGISTER after "no relay" (about line 6420,
    `cmp #3 + 25`) becomes `cmp #3 + 33`.
  - QUERY (about line 6739, `lda #17` before `sta cbuf`): `17` → `25`.

  `relay_ask` fills the cookie in at the end of each, so the callers only
  change their lengths.

- **REFUSED 2** (version) can now mean "the relay wants version 4". The
  refused line on the panel is fine; a clearer one for reason 2 ("UPDATE
  X-RACER") would help players after the switch.

## Testing it

From the relay repo, on the PC:

    python relay.py --v4-only                       # refuses version 3
    python fakeplayer.py --relay 127.0.0.1:6465 --game RACR --no-sums   # a version 4 player

The relay's console shows each join with `v=4`, and a CHALLENGE before
it is normal. Check: QUICK MATCH and a group join (one short wait for the
CHALLENGE), a second race after the first (the cookie is likely stale by
then: a CHALLENGE, then the lobby), registering a new name, renaming it,
the high-score pages, and a relay restart while in the menu (the next
request gets a CHALLENGE and goes on). `python test_relay.py` in the relay
repo runs the same protocol against fake players.

## Also pending (ask the owner first)

- `src/build.py`'s `RACER_RELAY` still defaults to `192.168.1.181:6465`;
  for the hosted relay it becomes `arena.nebulasleuth.com:6465`.
