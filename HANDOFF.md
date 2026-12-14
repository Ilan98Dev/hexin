# HANDOFF

Shared progress log for Hexin. See `AGENTS.md` for stable project facts.

## Current status

- **2026-12-14:** `~/Projects/Hexin` is the canonical monorepo and a git
  repository. Shell configs, Rust CLI source, both Go installers, the web
  bootstrap, the SDDM theme, brand assets and the Plymouth theme are all in one
  tree.
- `make check` passes from the monorepo: shell syntax, the rewritten 21-check
  installer smoke test, the Plymouth script syntax check, both Go packages and
  the Rust CLI tests.
- `hexin 0.2.2-4` has been built
  (`hexin-bin/hexin-build/hexin-0.2.2-4-x86_64.pkg.tar.zst`). The host still
  runs `0.2.2-3`; `0.2.2-3` was already confirmed to boot with the final
  Plymouth splash (bullets, wipe bar, no wordmark).
- Both Go installers are now self-contained: `backend.go` embeds
  `hexin-shell-install.sh` / `hexin-install.sh` with `go:embed`, and
  `--print-backend` reproduces the script byte-for-byte.
- The shell installer is named `hexin-shell-installer`; the review prompt asks
  for `INSTALL`.
- A one-command web installer exists: `installers/shell/install.sh` checks
  Arch/x86_64, downloads `hexin-shell-installer` from
  `https://hexin.dev/hexin-shell-installer`, verifies a SHA-256 (baked in by
  `scripts/build-installer.sh`), and runs it. `make installer` writes
  `dist/install.sh`, `dist/hexin-shell-installer` and the checksum.
- The old root `install.sh` is deleted.
- **Not published yet.** The `[hexin]` repo still serves an older build until
  `./scripts/publish-repo.sh --yes` is run.

## Done

- [2026-12-14, OpenCode] Rewrote `tests/install-smoke.sh` for the new
  architecture: backend embedding equality, shell simulation, the `[hexin]`
  block contract, simulated failure, non-root bootstrap refusal, and the
  bootstrap download/checksum/argument forwarding. 21 checks, no host writes.
- [2026-12-14, OpenCode] Added `scripts/build-installer.sh` and
  `make installer`; `.gitignore` now ignores `dist/`.
- [2026-12-14, OpenCode] Shell backend fixes: `HEXIN_SIM=1` no longer writes
  the repo block; added `as_user`, `HEXIN_USER_HOME`, `HEXIN_SDDM_DIR`,
  `HEXIN_SDDM_CONF`, `HEXIN_PLYMOUTH_REBUILD`, `HEXIN_UINPUT_CONF`; expanded
  the package set to match the distro; enables `sddm.service` only when no
  display manager is enabled; enables ydotool/uinput/input group;
  materializes with `--force --no-reload` after a backup.
- [2026-12-14, OpenCode] Distro backend fixes: `pacstrap -K -U` for local
  package files, `sddm` instead of `greetd`/`tuigreet`, `splash` on the kernel
  command line when the Plymouth hook exists, `hexin` installed from `[hexin]`
  after `pacstrap`, kitty/state-dir/NVIDIA steps also run for package-config
  installs, `partx -u` fallback when `partprobe` is missing, and
  `bootctl --no-variables` when efivars are unavailable.
- [2026-12-14, OpenCode] Rust CLI: a missing `~/.config/hypr` is materialized
  without prompting; an existing one still asks with **N** default, and
  `--force` does not skip the question. Added a test.
- [2026-12-14, OpenCode] Verified the shell backend end-to-end in an
  `archlinux:latest` container: `[hexin]` added, packages installed, `hexin`
  binary and configs present.
- [2026-12-14, OpenCode] Verified the distro backend inside a privileged
  container with a loop disk (see notes below).
- [2026-12-13, OpenCode] Consolidated the monorepo: synced `dotfiles/` from
  `Hyprunity`, synced `sddm/`, extracted the Rust CLI into `hexin-bin/cli/`,
  moved the installers to `installers/{distro,shell}`, and moved the published
  repo artifacts to `hexin-bin/repo/`.
- [2026-12-13, OpenCode] Archived the nested standalone git histories as bundles
  in `/tmp/opencode/hexin-standalone-git/` and removed the local nested `.git`
  directories (the GitHub repos remain the public mirrors).
- [2026-12-13, OpenCode] Added the Plymouth theme source and the sprite-based
  splash, `hexin-plymouth`, `plymouth/hexin/install.sh`,
  `scripts/install-sddm.sh`, `scripts/build-package.sh`,
  `scripts/publish-repo.sh`, `preview.sh`, the root `Makefile`, `.gitignore`,
  the monorepo `README.md` and a rewritten `AGENTS.md` / this `HANDOFF.md`.
- [2026-12-13, OpenCode] Bumped the CLI to `0.2.2`, built and installed
  `0.2.2-1` and then `0.2.2-3`.
- [2026-12-13, OpenCode] Fixed two Plymouth bugs found on the first boot:
  removed the duplicate `SetDisplayPromptFunction` registration (it reset the
  bullet count every keystroke) and made the progress bar indeterminate. Then
  changed the bar to fill left → right and wipe from the left edge rightwards,
  and removed the `HEXIN` wordmark.

## To do

1. **Install and reboot `0.2.2-4`** on the host once published (or from the
   local package) and re-check the splash/greeter. Do not restart
   `sddm.service` — it kills the live graphical session.
2. **Publish the package** to the `[hexin]` repo with
   `./scripts/publish-repo.sh --yes` after confirmation. Confirm via commit-SHA
   URLs that `0.2.2-4` is listed and that `hexin.db` / `hexin.files` are regular
   gzip files (raw.githubusercontent caches them for ~5 minutes).
3. **Host the bootstrap.** Upload `dist/install.sh` and
   `dist/hexin-shell-installer` to `https://hexin.dev/` so
   `curl -fsSL https://hexin.dev/install.sh | sudo bash` works.
4. **ISO work** (user-owned): ship `hexin-installer`, `hexin` and the prebuilt
   AUR packages in `/run/hexin/packages/*.pkg.tar.zst`; the distro backend
   auto-detects them. `HEXIN_EXTRA_PKGS` / `HEXIN_EXTRA_PKG_FILES` remain for
   custom payloads.
5. **Reconcile the live shell configs** with the package if needed; the
   installed configs live in `/usr/share/hexin/configs` and are only copied to
   `~/.config` by `hexin materialize` (which is destructive and asks first).
6. **Display mirroring** still needs a second physical monitor (blocked; host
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
- `HEXIN_SIM=1` must stay non-mutating. `HEXIN_DUMMY_FAIL=1` /
  `HEXIN_SIM_FAIL=1` must still produce the failure screen.
- To test the distro backend in Docker you need `--privileged`, a fake
  `/sys/firmware/efi`, a loop disk (`losetup -P`), devtmpfs-like partition
  nodes (create `/dev/loopNpX` from `/sys/class/block/.../dev`), and a
  `localectl list-keymaps` stub. Use `HEXIN_DESKTOP=minimal`, `HEXIN_AUR=0`,
  `HEXIN_LUKS=0`, `HEXIN_CONFIRM_ERASE=ERASE`, and
  `HEXIN_EXTRA_PKG_FILES` pointing at the built `hexin` package.
- Keep the `[hexin]` pacman block exactly as written in `AGENTS.md`. Use
  `repo-add` without `-R`, and replace the `hexin.db` / `hexin.files` symlinks
  with gzip copies.
