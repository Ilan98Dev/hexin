# Hexin Plymouth theme

A quiet boot splash for Hexin: the wolf mark, a real encrypted-disk password
field, and a slim wipe bar at the bottom.

![Hexin Plymouth preview](../preview.png)

Animated preview of the refresh loop (prompt, typing, caps-lock hint, fade-out):
[`../preview.mp4`](../preview.mp4), rendered offline from `hexin.script` by
[`../preview-video.py`](../preview-video.py).

## What changed from a plain static splash

- **A proper LUKS field.** A rounded surface with a lock mark, accent password
  bullets, a blinking caret and a caps-lock hint. The field fades in; the mark
  glides up to make room.
- **Pre-rendered labels.** `UNLOCK ENCRYPTED DISK`, `Enter your password` and
  `CAPS LOCK IS ON` are PNGs, not text. Plymouth's initramfs often has no
  usable font beyond its own default, so this keeps the layout identical on
  every machine.
- **A small bottom wipe bar.** The accent fill grows left to right, then the
  left edge sweeps right to clear it, and the cycle repeats. It is
  intentionally indeterminate, so it never looks stuck at 0% or 100% while
  Plymouth waits for LUKS.
- **No animation library.** Everything is sprites and a refresh callback, so
  the theme starts quickly and does not depend on QML or a compositor.

## Files

| File | Purpose |
| --- | --- |
| `hexin.plymouth` | Plymouth theme registration |
| `hexin.script` | Layout, password field, progress bar and transitions |
| `logo.png` | Wolf mark, trimmed with transparent breathing room |
| `glow.png` | Soft warm glow behind the mark |
| `field.png` | Password-field surface |
| `lock.png` | Lock mark inside the field |
| `label.png` | `UNLOCK ENCRYPTED DISK` |
| `placeholder.png` | `Enter your password` |
| `bullets.png` | 32 pre-rendered password dots |
| `caret.png` | Blinking caret |
| `caps.png` | Caps-lock warning |
| `progress-bg.png` | Progress track |
| `progress-fill.png` | Endless ping-pong progress fill |
| `install.sh` | Copy the theme and select it |

All coordinates are computed from `Window.GetWidth()` / `GetHeight()`, so the
theme scales to 1366×768, 1920×1080 and larger panels.

The boot bar is intentionally indeterminate: the accent fill grows left to
right, then its left edge sweeps right to clear it, and the cycle repeats until
the splash hands over to the display manager.

## Install

```bash
./install.sh              # copy to /usr/share/plymouth/themes/hexin + rebuild initramfs
./install.sh --no-initrd  # copy only, then run the command below yourself
sudo plymouth-set-default-theme -R hexin
```

When the `hexin` package is installed, the same theme lives in
`/usr/share/plymouth/themes/hexin` and the helper is on `PATH`:

```bash
hexin-plymouth            # enable + rebuild initramfs
hexin-plymouth --status   # print the configured theme
hexin-plymouth --disable  # reset to the distribution default
```

The helper and `install.sh` elevate through `sudo` in a terminal and `pkexec`
from a graphical session.

## Palette

The theme uses the Hexin palette baked into the PNGs:

| Role | Colour |
| --- | --- |
| Background top | `#0B0A0E` |
| Background bottom | `#070609` |
| Accent | `#F97316` |
| Accent highlight | `#FDBA74` |
| Field surface | `#14121C` |
| Field border | `#3A344C` |
| Label | `#A8A2B8` |
| Placeholder | `#6F6980` |
| Caps warning | `#FBBF24` |

To change the accent, regenerate `glow.png`, `bullets.png`, `caret.png` and
`progress-fill.png` with the new colour. Keep `logo.png` and the track
unchanged.

Local colour changes are preserved: the `hexin` package marks those four
recolourable sprites in `/usr/share/plymouth/themes/hexin` as package backup
files (`backup=()`), so upgrades keep modified copies and write the new defaults
as `.pacnew` instead of overwriting them; untouched code and layout files still
update normally. `hexin materialize` only writes `~/.config` and
`~/.local/bin`; it never touches system theme files. Likewise `./install.sh`
keeps existing modified files unless you pass `--force`.

## Testing the script

`hexin.script` is Plymouth's small scripting language, not Lua or QML. A full
visual test needs a boot or a VT. For a quick structural check:

```bash
sed -e 's/\bfun /function /g' -e 's/\bNULL\b/null/g' \
  hexin.script >/tmp/hexin-check.js
node --check /tmp/hexin-check.js
```

`./scripts/check.sh` in the repository root runs the same check. The real proof is a
reboot; keep a fallback kernel entry handy when changing the initramfs.
