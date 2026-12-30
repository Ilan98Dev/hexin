#!/usr/bin/env bash
# Smoke-test the installer layer without touching the host.
#
#   tests/install-smoke.sh
#
# Covers the embedded Bash backends, the simulations, the [hexin] repository
# contract and the one-command web bootstrap. It never writes outside its
# temporary directory and never runs pacman.
set -uo pipefail

REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d /tmp/opencode/hexin-smoke.XXXXXX)"
LOG="$WORK/commands.log"
PASS=0
FAIL=0

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

ok() { PASS=$((PASS + 1)); printf '  ok   %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$*"; }
skip() { printf '  skip %s\n' "$*"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

shell_sim() {
  local conf="$1" out="$2"
  shift 2
  env -i HOME="$WORK/home" PATH="/usr/bin:/bin" TERM=dumb \
    HEXIN_USER="hexin" HEXIN_DESKTOP=full HEXIN_CONFIGS=skip \
    HEXIN_UPDATE=0 HEXIN_SNAPSHOT=0 HEXIN_THEME=0 HEXIN_AUR=0 \
    HEXIN_PACMAN_CONF="$conf" HEXIN_DUMMY_SPEED=0 "$@" \
    bash "$REPO/installers/shell/hexin-shell-install.sh" >"$out" 2>&1
}

mkdir -p "$WORK/home" "$WORK/tmp"

echo "== shell syntax"
for script in \
  "$REPO/installers/shell/install.sh" \
  "$REPO/installers/shell/hexin-shell-install.sh" \
  "$REPO/installers/distro/hexin-install.sh"; do
  if bash -n "$script" 2>"$WORK/syntax.err"; then
    ok "bash -n $(basename "$script")"
  else
    bad "bash -n $(basename "$script"): $(cat "$WORK/syntax.err")"
  fi
done

echo "== embedded backends"
if [ ! -x "$REPO/installers/shell/hexin-shell-installer" ]; then
  (cd "$REPO/installers/shell" && go build -o hexin-shell-installer .)
fi
if [ ! -x "$REPO/installers/distro/hexin-installer" ]; then
  (cd "$REPO/installers/distro" && go build -o hexin-installer .)
fi
"$REPO/installers/shell/hexin-shell-installer" --print-backend >"$WORK/shell-backend.sh"
"$REPO/installers/distro/hexin-installer" --print-backend >"$WORK/distro-backend.sh"
check "shell binary embeds hexin-shell-install.sh" \
  'cmp -s "$WORK/shell-backend.sh" "$REPO/installers/shell/hexin-shell-install.sh"'
check "distro binary embeds hexin-install.sh" \
  'cmp -s "$WORK/distro-backend.sh" "$REPO/installers/distro/hexin-install.sh"'

echo "== shell installer simulation"
printf '[options]\nHoldPkg = pacman glibc\n' >"$WORK/pacman.conf"
cp "$WORK/pacman.conf" "$WORK/pacman.before"
shell_sim "$WORK/pacman.conf" "$WORK/sim.log" HEXIN_SIM=1
sim_rc=$?
check "simulation exits 0" '[ "$sim_rc" -eq 0 ]'
check "simulation prints steps" 'grep -q "^::step Preflight" "$WORK/sim.log" && grep -q "^::step Installing packages" "$WORK/sim.log"'
check "simulation installs the Hexin package" 'grep -q "pacman -S --needed --noconfirm.* hexin " "$WORK/sim.log"'
check "simulation installs the shell stack" 'grep -q " hyprland " "$WORK/sim.log" && grep -q " niri " "$WORK/sim.log" && grep -q " xwayland-satellite " "$WORK/sim.log" && grep -q " quickshell " "$WORK/sim.log" && grep -q " hexin " "$WORK/sim.log" && grep -q "cliphist" "$WORK/sim.log"'
check "simulation leaves pacman.conf alone" 'cmp -s "$WORK/pacman.conf" "$WORK/pacman.before"'
check "simulation leaves HOME untouched" '[ -z "$(find "$WORK/home" -mindepth 1 -print -quit)" ]'

echo "== package system theme backups"
pkgbuild="$REPO/hexin-bin/hexin-build/PKGBUILD"
sed -n '/^backup=(/,/^)/p' "$pkgbuild" >"$WORK/pkg-backup.txt"
check "PKGBUILD declares a backup array" '[ -s "$WORK/pkg-backup.txt" ]'
ply_ok=1
for base in bullets.png caret.png glow.png progress-fill.png; do
  grep -q "usr/share/plymouth/themes/hexin/$base" "$WORK/pkg-backup.txt" || ply_ok=0
done
check "PKGBUILD backs up the recolourable Plymouth sprites" '[ "$ply_ok" -eq 1 ]'
sddm_ok=1
for base in background.jpg theme.conf; do
  grep -q "usr/share/sddm/themes/hexin/$base" "$WORK/pkg-backup.txt" || sddm_ok=0
done
check "PKGBUILD backs up the mutable SDDM theme files" '[ "$sddm_ok" -eq 1 ]'
check "PKGBUILD does not mark theme code/layout files as backup" \
  '! grep -qE "hexin\.script|Main\.qml|hexin\.plymouth" "$WORK/pkg-backup.txt"'
check "install-sddm.sh preserves modified theme files unless --force" \
  'grep -q "keeping existing" "$REPO/scripts/install-sddm.sh" && grep -q -- "--force" "$REPO/scripts/install-sddm.sh"'
check "plymouth install.sh preserves modified theme files unless --force" \
  'grep -q "keeping existing" "$REPO/plymouth/hexin/install.sh" && grep -q -- "--force" "$REPO/plymouth/hexin/install.sh"'

if command -v unshare >/dev/null 2>&1 && unshare -r true >/dev/null 2>&1; then
  mkdir -p "$WORK/theme-bin" "$WORK/plythemes" "$WORK/sddm-theme" "$WORK/sddm-conf"
  printf '#!/bin/sh\nexit 0\n' >"$WORK/theme-bin/plymouth-set-default-theme"
  chmod 0755 "$WORK/theme-bin/plymouth-set-default-theme"
  install_ply() {
    env -i HOME="$WORK/home" PATH="$WORK/theme-bin:/usr/bin:/bin" \
      HEXIN_PLYMOUTH_DIR="$WORK/plythemes" \
      unshare -r bash "$REPO/plymouth/hexin/install.sh" "$@" >/dev/null 2>&1
  }
  install_ply --no-initrd
  printf 'custom-plymouth\n' >"$WORK/plythemes/glow.png"
  install_ply --no-initrd
  check "plymouth install.sh keeps a modified sprite" \
    'grep -qx custom-plymouth "$WORK/plythemes/glow.png"'
  install_ply --no-initrd --force
  check "plymouth install.sh --force restores the sprite" \
    'cmp -s "$REPO/plymouth/hexin/glow.png" "$WORK/plythemes/glow.png"'

  install_sddm() {
    env -i HOME="$WORK/home" PATH="/usr/bin:/bin" \
      HEXIN_SDDM_DIR="$WORK/sddm-theme" HEXIN_SDDM_CONF="$WORK/sddm-conf/hexin-theme.conf" \
      unshare -r bash "$REPO/scripts/install-sddm.sh" "$@" >/dev/null 2>&1
  }
  install_sddm
  printf '[General]\naccent=#123456\n' >"$WORK/sddm-theme/theme.conf"
  install_sddm
  check "install-sddm.sh keeps a modified theme.conf" \
    'grep -qx "accent=#123456" "$WORK/sddm-theme/theme.conf"'
  install_sddm --force
  check "install-sddm.sh --force restores theme.conf" \
    'cmp -s "$REPO/sddm/hexin/theme.conf" "$WORK/sddm-theme/theme.conf"'
else
  skip "user namespaces unavailable; skipping system theme install preservation checks"
fi

echo "== Hexin repository contract"
printf '[options]\nHoldPkg = pacman glibc\n' >"$WORK/pacman.conf"
shell_sim "$WORK/pacman.conf" "$WORK/repo.log" HEXIN_REPO_DRY_RUN=1
check "repository dry run completes" '[ -s "$WORK/repo.log" ]'
check "repository dry run prints the exact block" \
  'grep -qx "    \[hexin\]" "$WORK/repo.log" && grep -qx "    SigLevel = Optional TrustAll" "$WORK/repo.log" && grep -qx "    Server = https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/\$arch" "$WORK/repo.log"'
check "repository dry run does not edit the file" 'cmp -s "$WORK/pacman.conf" "$WORK/pacman.before"'

echo "== simulated failure"
shell_sim "$WORK/pacman.conf" "$WORK/fail.log" HEXIN_SIM=1 HEXIN_DUMMY_FAIL=1
fail_rc=$?
check "forced failure exits non-zero" '[ "$fail_rc" -ne 0 ]'
check "forced failure reports an error" 'grep -q "error:" "$WORK/fail.log"'

echo "== web bootstrap, non-root"
env -i HOME="$WORK/home" PATH="/usr/bin:/bin" TERM=dumb \
  bash "$REPO/installers/shell/install.sh" >"$WORK/nonroot.log" 2>&1
check "bootstrap refuses non-root" '[ $? -ne 0 ] && grep -q "Run the bootstrap as root" "$WORK/nonroot.log"'

echo "== web bootstrap, downloaded binary"
cat >"$WORK/fake-installer" <<'EOF'
#!/bin/sh
printf 'argc=%s\n' "$#" >>"$SMOKE_LOG"
for arg in "$@"; do printf 'arg=%s\n' "$arg" >>"$SMOKE_LOG"; done
EOF
chmod 0755 "$WORK/fake-installer"
SHA="$(sha256sum "$WORK/fake-installer" | cut -d' ' -f1)"
run_bootstrap() {
  local url="$1" sha="$2"
  shift 2
  : >"$WORK/commands.log"
  env -i HOME="$WORK/home" PATH="/usr/bin:/bin" TMPDIR="$WORK/tmp" TERM=dumb \
    SMOKE_LOG="$WORK/commands.log" HEXIN_INSTALLER_URL="$url" \
    HEXIN_INSTALLER_SHA256="$sha" \
    script -qec "unshare -r bash '$REPO/installers/shell/install.sh' $*" /dev/null \
    >"$WORK/bootstrap.log" 2>&1
}

if command -v unshare >/dev/null 2>&1 && command -v script >/dev/null 2>&1 &&
  unshare -r true >/dev/null 2>&1; then
  run_bootstrap "file://$WORK/fake-installer" "$SHA" "--sim --probe"
  check "bootstrap runs the downloaded binary" '[ -f "$WORK/commands.log" ] && grep -q "argc=2" "$WORK/commands.log"'
  check "bootstrap forwards arguments" 'grep -qx "arg=--sim" "$WORK/commands.log" && grep -qx "arg=--probe" "$WORK/commands.log"'
  check "bootstrap cleans its temporary download" '[ -z "$(find "$WORK/tmp" -mindepth 1 -print -quit)" ]'

  run_bootstrap "file://$WORK/fake-installer" "0000000000000000000000000000000000000000000000000000000000000000" "--sim"
  bad_rc=$?
  check "bootstrap rejects a bad checksum" '[ "$bad_rc" -ne 0 ] && grep -q "checksum mismatch" "$WORK/bootstrap.log"'
else
  skip "user namespaces or script(1) unavailable"
fi

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || { echo "work dir: $WORK"; trap - EXIT; exit 1; }
