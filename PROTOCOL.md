# HyperX Cloud Alpha 2 Wireless base station: lighting protocol

Reverse-engineered on Linux in November 2026: probing from Linux, and USB captures of NGENUITY 3.2.0 running in a
Windows VM with the base station passed through. Base station firmware 61.29 (controller) / 41.29 (audio and radio).
Not affiliated with HyperX or HP. Use at your own risk.

## Devices

The base station is a small USB hub with two devices behind it:

| USB ID | What |
|---|---|
| `03f0:0abe` | audio + wireless radio (USB Audio Class, media keys) |
| `03f0:08be` | "Wireless Controller" microcontroller: drives the LEDs; HID interfaces 0-3 |

All commands below go to **`03f0:08be` interface 2** (vendor usage page `0xff13`) as 64-byte interrupt OUT
reports through its hidraw node. The first byte is also the HID report ID.

    [cmd] [sub] [payload…]   zero-padded to 64 bytes

- Every command is acknowledged: `ff 01 … <cmd> <sub>` (cmd/sub at bytes 14/15). Rejected: `ff 02 … <cmd> <sub> 02`.
- Data replies come back as `cmd + 1` (e.g. `52 01` → `53 01 …`).

## Ring (21 LEDs, streamed)

LED 0 is at 6 o'clock; indices run clockwise (about 5 at 9 o'clock, 10 at 12, 15 at 3).

    44 02 00 00 + 60 bytes    page 0: LEDs 0-19 as R G B
    44 02 01 00 + 60 bytes    page 1: LED 20, then zeros
    44 01 02                  show the frame

- There is **no effect or "set colour" command**. NGENUITY draws every effect itself and streams frames at ~22 fps.
- When frames stop, the base station **falls back to its onboard rainbow after about 1-2 seconds**. One frame
  every 0.5 s holds a colour steadily; `hyperx-ring` sends one every 0.4 s.
- Colours are plain RGB at full scale. "Lights off" is all-black frames.
- No setup command is needed before streaming.

## Brightness

    40 01 00 00 <0-255>       ring brightness, applied by the base station

This is NGENUITY's lighting brightness slider. It does **not** affect the buttons.

## Buttons (6, stored on the base station)

    44 03 01 01 00 02                 prepare
    44 04 00 00 + 6 × (R G B)         one colour per button
    42 02 02 00 06                    apply (nothing changes without it)

- The colours persist after NGENUITY quits, so they only need sending once.
- **Pure black (`000000`) is ignored.** `010101` looks off.
- Button brightness is the colour value itself: send a dimmer colour.
- NGENUITY's default colours: `3c0a5a 001ec8 18fff0 c81400 f7ad00 3cdc14`.

## Audio settings (stored on the base station)

    60 02                      read  -> 61 02 5a 00 <12-byte block> …
    60 01 + 12-byte block      write the whole block (NGENUITY 3.3.1's exact format)

| Block byte | Reply byte | Setting | Range |
|---|---|---|---|
| 0 | 4 | mic mute | 0/1 |
| 1 | 5 | mic volume | 0-20 |
| 4 | 8 | mic monitoring (sidetone) on | 0/1 |
| 5 | 9 | mic monitoring level | 0-20 |
| 8 | 12 | game/chat balance | `7b` all game … `80` centre … `85` all chat |
| 9 | 13 | headphones on (0 = muted) | 0/1 |
| 10 | 14 | headset volume | 0-20 |
| 11 | 15 | hardware EQ preset | 1-3 (no audible effect on Linux in testing) |

Ranges were measured by turning the dock's own knob to its limits. Write the block back read-modify-write: bytes 2, 3,
6 and 7 are unknown and must be preserved.

The dock reports every change made on the hardware as an unsolicited event `fb <id> <value>`:
`0d` mic mute, `0e` mic monitoring on/off (01 = off), `10` mic volume, `13` battery %, `17` game/chat,
`18` headphone mute (01 = muted), `19` volume, `1a` EQ preset, `1d` mic monitoring level (followed by its maximum, `14`).

## The dock's keys

The six keys mostly switch what the knob adjusts; the knob's LED ring then shows the level, and the mode times out.
Top-left: mic volume. Top-middle: game/chat (hold = centre). Top-right: mic monitoring level (hold = on/off).
Bottom-left: headphone mute. Bottom-middle: EQ preset. Bottom-right: play/pause. Knob: volume; press = mic mute.

## Other commands seen

| Packet | Reply | Meaning |
|---|---|---|
| `10 01` | `11 01 <serial> …` | identity query (NGENUITY's first command) |
| `52 01` | `53 01 <0/1>` | headset connected |
| `50 02` | `51 02 <battery %> …` | battery |
| `60 02` | `61 02 …` | audio settings block (see above, and [HeadsetControl](https://github.com/Sapd/HeadsetControl)) |
| `62 02` / `62 01 <v>` | `63 02 <v>` | unknown flag (NGENUITY 3.3.1 writes 00 then 01 when switching the active sound device) |
| `20 04` | `21 04 …` | button-function table (read) |
| `66 02 <n> …` | `67 02 …` | equaliser pages (read) |

NGENUITY's start-up order: `10 01`, `52 01`, `50 02`, `40 01 00 00 ff`, `20 05`, `22 07`, the three button commands,
then the frame stream. Quitting NGENUITY sends nothing; the ring returns to the rainbow on its own.

## Do not send

**`10 02` reboots the controller and cycles the radio through its bootloader.** It recovered by itself here, but
treat `10`-`15` and `f0`-`ff` as system/update commands and leave them alone.

## Capturing tips

- Capturing with a VM: Linux `usbmon` sees the traffic of a device passed through to QEMU.
- If Linux has been talking to the base station, a QEMU takeover can leave the controller accepting writes but never
  replying. Unplug and replug it before starting the VM.
