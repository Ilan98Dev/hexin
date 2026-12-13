# HANDOFF

Shared progress log for Hexin. See `AGENTS.md` for stable project facts.

## Current status

- **2026-12-13:** `~/Projects/Hexin` is the canonical monorepo and a git
  repository (`cfbc34a`). Shell configs, Rust CLI source, both Go installers,
  the SDDM theme, the brand assets and the Plymouth theme are all in one tree.
- `make check` passes from the monorepo: shell syntax, the 60-check installer
  smoke test, the Plymouth script syntax check, both Go packages and the Rust
  CLI tests.
- `hexin 0.2.2-3` is **installed on the host**. The package owns both theme
  directories and `/usr/share/hexin/bin`; the installed Plymouth script and
  SDDM `Main.qml` match the monorepo source.
- The Plymouth theme is selected (`plymouth-set-default-theme` → `hexin`) and
  the initramfs was rebuilt for `linux-cachyos` and `linux-cachyos-lts`.
  SDDM selects `hexin` via `/etc/sddm.conf.d/hexin-theme.conf`; the older
  `/etc/sddm.conf.d/theme.conf` was also pointed at `hexin` so it cannot
  override it with the missing `sword` theme.
- `0.2.2-3` fixes the LUKS field (the old script registered the password
  callback for the prompt callback too, which reset the bullets on every
  keystroke), replaces the determinate bar with a left-to-right fill/wipe loop,
  and removes the `HEXIN` wordmark. It needs one more reboot check.
- **Not published yet.** The `[hexin]` repo still serves `0.2.0-25` until
  `./scripts/publish-repo.sh --yes` is run.

## Done

- [2026-12-13, OpenCode] Consolidated the monorepo: synced `dotfiles/` from
  `Hyprunity`, synced `sddm/`, extracted the Rust CLI into `hexin-bin/cli/`,
  moved the installers to `installers/{distro,shell}`, and moved the published
  repo artifacts to `hexin-bin/repo/`.
- [2026-12-13, OpenCode] Archived the nested standalone git histories as bundles
  in `/tmp/opencode/hexin-standalone-git/` and removed the local nested `.git`
  directories (the GitHub repos remain the public mirrors).
- [2026-12-13, OpenCode] Added the Plymouth theme source: pre-rendered wolf
  mark, wordmark, password field, lock, bullets, caret, caps-lock hint and
  progress track/fill.
- [2026-12-13, OpenCode] Added `hexin-plymouth` (in `dotfiles/bin/`) and
  `plymouth/hexin/install.sh`; both elevate through sudo in a terminal and
  pkexec in a graphical session.
- [2026-12-13, OpenCode] Added `scripts/install-sddm.sh`,
  `scripts/build-package.sh`, `scripts/publish-repo.sh`, `preview.sh`, a root
  `Makefile`, `.gitignore`, the monorepo `README.md` and a rewritten
  `AGENTS.md` / this `HANDOFF.md`.
- [2026-12-13, OpenCode] Extended `install.sh` to install/select the SDDM and
  Plymouth themes when those tools are present (`HEXIN_THEMES=0` skips).
- [2026-12-13, OpenCode] Extended `tests/install-smoke.sh` with an isolated
  theme-integration pass (temp theme paths, stubbed `sddm` /
  `plymouth-set-default-theme`). Fixed the Makefile `check-shell` rule, the
  `check-plymouth` temp suffix, and ensured the main smoke install runs with
  `HEXIN_THEMES=0` so it never writes to `/usr/share`.
- [2026-12-13, OpenCode] Installer backends now select the themes: the
  converter uses `plymouth-set-default-theme -R hexin` and writes
  `/etc/sddm.conf.d/hexin-theme.conf`; the full-disk backend adds the
  `plymouth` hook, installs `plymouth`, and selects the theme when present.
- [2026-12-13, OpenCode] Bumped the CLI to `0.2.2` and built the
  `hexin 0.2.2-1` package from the monorepo.
- [2026-12-13, OpenCode] Installed `0.2.2-1` on the host (the theme files had
  been copied by hand, so the upgrade needed
  `--overwrite '/usr/share/{plymouth,sddm}/themes/hexin/*'`), selected the
  Plymouth theme with `-R`, rebuilt both initramfs images and pointed the SDDM
  config files at `hexin`.
- [2026-12-13, OpenCode] Fixed two Plymouth bugs found on the first boot:
  removed the duplicate `SetDisplayPromptFunction` registration (it reset the
  bullet count every keystroke) and made the progress bar indeterminate. Then
  changed the bar to fill left → right and wipe from the left edge rightwards,
  and removed the `HEXIN` wordmark. Built and installed `0.2.2-3`, dropped
  `segment.png` / `wordmark.png`, and refreshed the previews and READMEs.
- [2026-12-12, OpenCode] Previous release `hexin 0.2.0-25` shipped the logo
  contrast fix and the wallpaper-picker focus fix; host and published repo
  matched at that point.

## To do

1. **Reboot** and check the final splash: the LUKS field should draw a bullet
   per character, the caps-lock hint should appear, and the bottom bar should
   fill left → right then wipe from the left. Then log out/in to confirm the
   SDDM greeter.
2. **Publish the package** to the `[hexin]` repo with
   `./scripts/publish-repo.sh --yes` once the boot check passes. Confirm the
   raw CDN lists `0.2.2-3`, `0.2.0-25` still returns HTTP 200, and
   `hexin.db` / `hexin.files` are regular gzip files (not symlinks).
3. **Reconcile the live shell configs** with the package if needed; the
   installed configs live in `/usr/share/hexin/configs` and are only copied to
   `~/.config` by `hexin materialize` (which is destructive and asks first).
4. **Display mirroring** still needs a second physical monitor (blocked; host
   has one display).

## Notes for the next agent

- The user owns ISO/archiso builds and final distribution. Do not create ISOs
  or touch `~/unityos-iso`; never write to `~/Pictures/Wallpapers`.
- The root repo has no remote yet. The intended remote is the Hexin GitHub
  repository; do not push or publish without confirmation. The archived
  bundles in `/tmp/opencode/hexin-standalone-git/` are only a safety net.
- `hexin-bin/repo/x86_64` is a local mirror of the published artifacts and is
  git-ignored. The real repo branch is published by `scripts/publish-repo.sh`.
- The Plymouth script is sprite-based on purpose: `Image.Text` needs a font
  inside the initramfs. If you add labels, pre-render them into PNGs instead.
- The preview is generated by `./plymouth/preview.sh` (ImageMagick). Update the
  preview whenever the layout or palette changes.
- `HEXIN_THEMES=0` keeps the shell installer from touching system theme paths;
  `HEXIN_SDDM_DIR`, `HEXIN_SDDM_CONF`, `HEXIN_PLYMOUTH_DIR` and
  `HEXIN_PLYMOUTH_REBUILD=0` keep the smoke test off the real `/usr/share`.
- Keep the `[hexin]` pacman block exactly as written in `AGENTS.md`. Use
  `repo-add` without `-R`, and replace the `hexin.db` / `hexin.files` symlinks
  with gzip copies.
