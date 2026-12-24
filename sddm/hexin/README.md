# Hexin SDDM theme

Greeter theme for Hexin, matching the in-session lock screen:

- clock and date in the top-left
- hostname / Caps Lock indicator in the top-right
- account avatar, name and password field near the bottom centre
- session picker bottom-left, power menu bottom-right

Its wallpaper and palette come from `theme.conf`. Settings > Lockscreen in the
Hexin shell edits those values for you.

## Files

| File | Purpose |
| --- | --- |
| `Main.qml` | Greeter layout, login, user and session handling |
| `theme.conf` | Background, palette and font values |
| `metadata.desktop` | SDDM theme registration |
| `background.jpg` | Bundled Hexin wallpaper |
| `logo.png` | Bundled Hexin wolf mark (kept for future use) |

## Settings > Lockscreen

The shell's Settings page writes only `~/.config/hexin/settings.json`. When you
press **Apply**, it calls the `hexin-sddm-theme` helper through `pkexec`; the
helper copies the chosen picture into this directory and rewrites `theme.conf`.
The greeter reads that file at login, so no session restart is needed.

- Leave **Image** and the colour fields empty to use the current desktop
  wallpaper and palette at the moment you press **Apply**. The greeter cannot
  read the live desktop settings itself, so **Apply** snapshots them.
- **Apply** asks for your password once. **Follow desktop** clears the
  overrides; press **Apply** afterwards to push them to the system theme.
- The in-session lock screen (idle timeout or the lock shortcut) already follows
  Wallpaper and Appearance on its own; this page only configures SDDM.

Applied settings are kept across upgrades: the `hexin` package marks
`theme.conf` and `background.jpg` in `/usr/share/sddm/themes/hexin` as package
backup files, so `pacman -Syu` keeps modified copies (and writes the new
defaults as `.pacnew`) instead of resetting the greeter to the stock Hexin
palette. `hexin materialize` never writes to `/usr/share`, and
`./scripts/install-sddm.sh` keeps existing modified files unless called with
`--force`.

The helper is installed as `/usr/share/hexin/bin/hexin-sddm-theme` (or
`~/.local/bin/hexin-sddm-theme` for the source checkout) and can also be run by
hand:

```sh
sudo hexin-sddm-theme --theme-dir /usr/share/sddm/themes/hexin \
  --wallpaper ~/Pictures/Wallpapers/example.png \
  --accent '#f97316' --base '#121118' --text '#f3f4f6' \
  --secondary '#7c3aed' --dim 0.10
```

`--accent`, `--base`, `--text`, `--secondary`, `--danger`, `--warning` and
`--dim` are all optional; omitted values keep what is already in `theme.conf`.

## Install

From the monorepo root, the helper copies the theme and selects it:

```sh
./scripts/install-sddm.sh            # keeps modified theme files
./scripts/install-sddm.sh --force    # restore the shipped theme files
```

Or do it by hand:

```sh
sudo install -d /usr/share/sddm/themes/hexin
sudo cp -r ./* /usr/share/sddm/themes/hexin/
sudo install -d /etc/sddm.conf.d
printf '[Theme]\nCurrent=hexin\n' | sudo tee /etc/sddm.conf.d/hexin-theme.conf
```

Or add `Current=hexin` under `[Theme]` in `/etc/sddm.conf`. The `hexin`
package already installs the files in `/usr/share/sddm/themes/hexin`; only
the `Current=hexin` selection is needed.

## Test without logging out

```sh
sddm-greeter-qt6 --test-mode --theme "$PWD"
```

On systems where `sddm-greeter` is the Qt 6 binary, that name works too. The
theme declares Qt 5.15 imports so either greeter can load it, but the Qt 6
greeter is the one Hexin's SDDM uses.

Use the password field as usual; in test mode the greeter authenticates against
the real PAM stack but does not start a session.

## Notes

- Requires `sddm` and Qt 6 (`qt6-declarative`).
- Icons use Font Awesome code points from the Nerd Font family the Hexin shell
  already ships with (`JetBrainsMono Nerd Font`). If the family is missing the
  text still renders, but the small menu icons may show as boxes.
- `background.jpg` is the bundled `assets/wallpaper.jpg`. Replace it to change
  the greeter picture without touching the shell's wallpaper.
- The greeter never reads `~/.config`, so settings, wallpaper and fonts are
  bundled into this directory. That is why **Apply** copies the picture in
  rather than pointing at the user's home.
- `dim` is clamped to 0–0.7. When `text` is dark the theme switches the
  top/bottom scrim to white, so a light palette stays readable.
