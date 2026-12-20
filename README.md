# HyperX Cloud Alpha 2 Dock

An Omarchy bar widget for the **HyperX Cloud Alpha 2 Wireless** base station, without NGENUITY: a labelled drawing
of the dock with working controls (volume, mic mute, mic volume, mic monitoring, game/chat balance, headphone mute,
play/pause, battery), plus its lighting (ring colour and brightness, button colour and brightness).

| Dock | Lighting |
|---|---|
| ![Dock tab: a drawing of the base station with its live ring and key colours, and the volume slider](docs/dock.png) | ![Lighting tab: ring colour, button colours and brightness](docs/lighting.png) |

**On Windows?** The same controls as a tray app: [hyperx-alpha2-dock-windows](https://github.com/takatakatakatak/hyperx-alpha2-dock-windows).

> [!IMPORTANT]
> **This is ONLY for the HyperX Cloud Alpha 2 Wireless base station** (the dock that ships with the headset,
> USB `03f0:08be`). It does not work with any other HyperX headset, dongle, keyboard or mouse, including other
> Cloud Alpha models and the wired Cloud Alpha 2. Other devices speak other protocols. Without that exact base
> station plugged in, the widget stays hidden and the service sends nothing.

Check you have it:

```bash
lsusb | grep 03f0:08be
```

You should see `HP, Inc HyperX Cloud Alpha 2 Wireless Controller`.

Not affiliated with HyperX or HP. The protocol was reverse-engineered (see [PROTOCOL.md](PROTOCOL.md)); use at your own risk.

> [!NOTE]
> **This replaces NGENUITY; it is not meant to run alongside it.** NGENUITY is Windows-only, so on Linux there is
> nothing to uninstall, but don't run it in a Windows VM with the base station passed through while this is set up:
> both would stream frames to the ring.
>
> It is deliberately small: the base station's core controls in one bar widget. **Not included:** spatial /
> surround sound, EQ editing, mic effects such as noise reduction, key remapping and macros, firmware updates, and
> other HyperX devices.

## What it does

- **Bar:** a small ring in the current ring colour. Click it for the panel. Middle-click toggles the ring off and on.

**Dock tab:** the base station drawn with its real ring and key colours, each key labelled, and a tooltip saying what
the physical key does. Clicking does the same job from the desktop:

| Key on the dock | What the real key does | In the panel |
|---|---|---|
| Knob | turn = headset volume, press = mic mute | volume slider; click the knob's centre to mute the mic |
| Top-left (mic) | press, then turn the knob: mic volume | mic volume slider |
| Top-middle (controller/chat) | press, then turn the knob: game/chat balance; hold = centre | balance slider + Centre |
| Top-right (mic + headset) | press, then turn the knob: mic monitoring level; hold = on/off | on/off switch + level |
| Bottom-left (speaker) | mute / unmute the headphones | toggles headphone mute (key shows "Muted") |
| Bottom-middle (EQ) | press, then turn the knob: hardware EQ preset 1-3 | note only: no audible difference on Linux in testing |
| Bottom-right (play/pause) | play / pause | plays / pauses your media player (MPRIS) |

While a level changes (a slider here or the knob on your desk), the drawn ring turns into a level meter and the
centre shows the percentage, like the dock. The panel follows the real dock every 2 seconds while it's open, and the
header shows headset status and battery. All levels are 0-20 on the dock (shown as 0-100 %).

**Lighting tab:** ring colour (presets, your theme accent, or any hex code), off, or the dock's own rainbow, plus
brightness; button colour, off, or the dock's own six colours, plus brightness.

Changes made from the command line (`hyperx-ring`, below) show up in the panel within a few seconds.

## How it works, and why there is a service

The base station has no "set colour and keep it" command for the ring. NGENUITY draws every effect itself and
streams frames to the dock about 22 times a second; when the frames stop, the dock falls back to its rainbow within
a second or two. So a small background service, `hyperx-ring`, resends the ring colour every 0.4 seconds
(about 0.3% of one CPU core, ~12 MB of memory). The button colours are stored on the dock, so they are sent once.

The widget is only a front end to that service. Everything is bundled in this plugin: `bin/hyperx-ring` (Python 3,
standard library only), the `setup` script and this README.

## Install

```bash
omarchy plugin add https://github.com/takatakatakatak/omarchy-hyperx-alpha2-dock.git --enable
```

Or find **HyperX Cloud Alpha 2 Dock** in the Omarchy plugin store.

Then run the one-time setup, either from the widget's **Set up** button (it opens a terminal) or yourself:

```bash
bash ~/.config/omarchy/plugins/io.github.takatakatakatak.hyperx-dock/setup
```

Setup prints every command before running it. It does two things:

1. **A udev rule** (needs `sudo`), so you can use the base station's lighting interface without root:

   ```
   /etc/udev/rules.d/70-hyperx-cloud-alpha2-dock.rules
   SUBSYSTEM=="hidraw", ATTRS{idVendor}=="03f0", ATTRS{idProduct}=="08be", IMPORT{builtin}="usb_id"
   SUBSYSTEM=="hidraw", ATTRS{idVendor}=="03f0", ATTRS{idProduct}=="08be", ENV{ID_USB_INTERFACE_NUM}=="02", TAG+="uaccess"
   ```

   `uaccess` grants access only to the person logged in at the desk, not every account (unlike `MODE="0666"`).
   It covers only **interface 2** of the controller (`08be`), the lighting channel. The controller's other
   interfaces, which carry the dock's own button presses, and the audio device stay root-only. The first line
   only loads udev's `usb_id` helper so the interface number is known. The `70-` prefix must stay: it has to sort
   before `73-seat-late.rules`.

2. **A user service**, `~/.config/systemd/user/hyperx-ring.service`, started now and at every login. It runs
   `bin/hyperx-ring daemon` from the plugin folder, so plugin updates update it too.

Your settings are kept in `~/.config/hyperx-ring/state`.

## Command line

```bash
H=~/.config/omarchy/plugins/io.github.takatakatakatak.hyperx-dock/bin/hyperx-ring
python3 $H set ff0000              # ring colour
python3 $H off                     # ring dark
python3 $H rainbow                 # hand the ring back to the dock's rainbow
python3 $H buttons 00ff00          # button colour (or: off, default)
python3 $H brightness 128          # ring brightness 0-255
python3 $H button-brightness 40    # button brightness 0-100 %
python3 $H status
python3 $H audio                   # headset, battery and audio settings (read only)
python3 $H audio-set mic_volume=19 sidetone=1   # mic_mute, mic_volume, sidetone, sidetone_level,
                                   # chat (-5..5), headphone_mute, volume; levels 0-20
```

`audio-set` changes settings the way NGENUITY does: it reads the dock's 12-byte audio block, changes only the values
you name, writes the block back and reads it again to check. Values outside the measured ranges are refused.

## Remove

Undo the setup first, then remove the widget:

```bash
bash ~/.config/omarchy/plugins/io.github.takatakatakatak.hyperx-dock/setup --remove
omarchy plugin remove io.github.takatakatakatak.hyperx-dock
```

`setup --remove`:

- puts the dock's own button colours and ring rainbow back
- stops, disables and deletes the user service
- deletes the udev rule and reloads udev rules
- **takes back the access the rule already granted.** Deleting the rule alone is not enough: the access list (ACL)
  on the controller's existing `/dev/hidraw*` nodes stays until the device is re-created. Setup clears it with
  `sudo setfacl -b`. Unplugging and replugging the base station (or rebooting) does the same.

Check that no access is left. Each node should list only `user::`, `group::` and `other::`, with no named user:

```bash
for d in /sys/class/hidraw/hidraw*; do grep -qi '^HID_ID=.*:000003F0:000008BE$' "$d/device/uevent" && getfacl -p "/dev/${d##*/}"; done
```

Your saved colours stay in `~/.config/hyperx-ring`; delete that folder if you don't want them.

## Notes

- **Don't run NGENUITY at the same time** (for example in a Windows VM with the dock passed through). Both would
  stream frames to the ring.
- Unplugging the base station, suspend, or passing it to a VM is handled: the service waits and picks it up again.
- The base station's own volume-knob light follows the ring brightness.
- If your Windows microphone level seems stuck at 0%, that is not this plugin: the headset reports a fixed volume
  range over USB by design, and the headset's own mic mute (light on the mic) silences it completely.

## Tested on

- HyperX Cloud Alpha 2 Wireless, base station firmware 61.29 / 41.29, Linux 7.2, Omarchy

Reports from other firmware versions are welcome. Please open an issue with `lsusb | grep 03f0` and what worked.

## Licence

MIT
