#!/usr/bin/env bash
# =====================================================================
#  hexin-shell-install.sh — backend for hexin-shell-installer.
#
#  Adds the Hexin desktop to an existing Arch Linux install:
#    1. Preflight checks
#    2. Optional safety Btrfs snapshot
#    3. Adds the official [hexin] pacman repository to pacman.conf
#    4. Optional full system update
#    5. Optional AUR helper installation
#    6. Installs selected desktop packages (hyprland, quickshell, hexin)
#    7. Applies or merges dotfiles via hexin materialize
#    8. Optional theming setup
#    9. Verifies configuration via hexin doctor
#
#  Contract:
#    env   HEXIN_USER HEXIN_DESKTOP(full|minimal|bare) HEXIN_CONFIGS(backup|merge|skip)
#          HEXIN_UPDATE HEXIN_SNAPSHOT HEXIN_THEME HEXIN_AUR   (the last four: 0/1)
#          HEXIN_REPO_URL      override the [hexin] Server line
#          HEXIN_PACMAN_CONF   alternate pacman.conf (testing)
#          HEXIN_REPO_DRY_RUN  print the repo change instead of writing it
#          HEXIN_SIM           1 = simulation mode (safe preview)
#          HEXIN_DUMMY_FAIL    1 = force simulated failure
#    out   "::step <label>"      -> sets the step label in the UI
#          "::progress <0-100>"  -> sets the progress bar
#          anything else         -> shown in the log pane
#    exit  0 = success screen, non-zero = failure screen
# =====================================================================

set -euo pipefail

: "${HEXIN_USER:?HEXIN_USER not set}"
: "${HEXIN_DESKTOP:?HEXIN_DESKTOP not set}"
: "${HEXIN_CONFIGS:?HEXIN_CONFIGS not set}"

SPEED="${HEXIN_DUMMY_SPEED:-0.25}"
FAIL="${HEXIN_DUMMY_FAIL:-0}"
SIM="${HEXIN_SIM:-0}"

step()     { echo "::step $*"; }
progress() { echo "::progress $1"; }
run_sim()  { echo "\$ $*"; sleep "$SPEED"; }

if [[ "$FAIL" == "1" && "$SIM" == "0" ]]; then
  # Simulated failure requested
  SIM=1
fi

PACMAN_CONF="${HEXIN_PACMAN_CONF:-/etc/pacman.conf}"
REPO_URL="${HEXIN_REPO_URL:-https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/\$arch}"
REPO_DRY_RUN="${HEXIN_REPO_DRY_RUN:-0}"

if [[ "$REPO_DRY_RUN" == "1" ]]; then
  SIM=1
fi

as_root() {
  if [[ "$(id -u)" -eq 0 || ( -w "$PACMAN_CONF" && -w "$(dirname "$PACMAN_CONF")" ) ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    if ! sudo -n true 2>/dev/null; then
      echo "error: sudo needs a password. Run the installer with sudo, or run 'sudo -v' first." >&2
      return 1
    fi
    sudo -n "$@"
  else
    echo "error: root is required to edit $PACMAN_CONF (no sudo found)" >&2
    return 1
  fi
}

USER_HOME="${HEXIN_USER_HOME:-$(getent passwd "$HEXIN_USER" 2>/dev/null | cut -d: -f6 || true)}"
if [[ -z "$USER_HOME" ]]; then
  USER_HOME="/home/$HEXIN_USER"
fi

as_user() {
  if [[ "$(id -un 2>/dev/null || true)" == "$HEXIN_USER" ]]; then
    env HOME="$USER_HOME" "$@"
  elif [[ "$(id -u)" -eq 0 ]] && command -v runuser >/dev/null 2>&1; then
    runuser -u "$HEXIN_USER" -- env HOME="$USER_HOME" "$@"
  else
    sudo -H -u "$HEXIN_USER" env HOME="$USER_HOME" "$@"
  fi
}

SDDM_DIR="${HEXIN_SDDM_DIR:-/usr/share/sddm/themes/hexin}"
SDDM_CONF="${HEXIN_SDDM_CONF:-/etc/sddm.conf.d/hexin-theme.conf}"
PLYMOUTH_REBUILD="${HEXIN_PLYMOUTH_REBUILD:-1}"
UINPUT_CONF="${HEXIN_UINPUT_CONF:-/etc/modules-load.d/uinput.conf}"

if [[ "$SIM" == "1" ]]; then
  echo "[sim] running installation simulation"
  echo "[sim] user=$HEXIN_USER desktop=$HEXIN_DESKTOP configs=$HEXIN_CONFIGS"
  echo "[sim] update=$HEXIN_UPDATE snapshot=$HEXIN_SNAPSHOT theme=$HEXIN_THEME aur=$HEXIN_AUR"
fi

# ── 1. Preflight ──────────────────────────────────────────────────────
step "Preflight"
progress 3
if [[ "$SIM" == "1" ]]; then
  run_sim "test -z \"\$(ls /var/lib/pacman/db.lck 2>/dev/null)\"   # no pacman lock"
else
  if [[ -f /var/lib/pacman/db.lck ]]; then
    echo "error: pacman database is locked (/var/lib/pacman/db.lck exists)" >&2
    exit 1
  fi
  if ! id "$HEXIN_USER" >/dev/null 2>&1; then
    echo "error: target user '$HEXIN_USER' does not exist" >&2
    exit 1
  fi
  echo "preflight checks passed"
fi
progress 8

# ── 2. Safety snapshot ────────────────────────────────────────────────
if [[ "$HEXIN_SNAPSHOT" == "1" ]]; then
  step "Safety snapshot"
  if [[ "$SIM" == "1" ]]; then
    run_sim "btrfs subvolume snapshot -r / /.snapshots/pre-hexin-\$(date +%Y%m%d%H%M%S)"
  else
    root_fs="$(findmnt -no FSTYPE / 2>/dev/null || true)"
    if [[ "$root_fs" != "btrfs" ]] || ! command -v btrfs >/dev/null 2>&1; then
      echo "notice: root filesystem is not Btrfs, skipping filesystem snapshot"
    elif ! as_root test -d /.snapshots || ! as_root btrfs subvolume show /.snapshots >/dev/null 2>&1; then
      # Snapshotting / into a plain directory inside / nests every later
      # snapshot. The installer mounts @snapshots at /.snapshots; on a hand
      # built system without it, skip instead of creating a fragile layout.
      echo "notice: /.snapshots is not a Btrfs subvolume, skipping the snapshot"
      echo "notice: after installing, run 'pkexec hexin-snapshot' once @snapshots is mounted"
    else
      echo "creating read-only Btrfs snapshot of / ..."
      snap_dest="/.snapshots/pre-hexin-$(date +%Y%m%d%H%M%S)"
      as_root btrfs subvolume snapshot -r / "$snap_dest"
      echo "safety snapshot created: $snap_dest"
    fi
  fi
  progress 12
fi

# ── 3. Hexin package repository ───────────────────────────────────────
step "Hexin repository"
if [[ ! -f "$PACMAN_CONF" ]]; then
  echo "error: $PACMAN_CONF not found" >&2
  exit 1
fi

repo_present=0
grep -qE '^[[:space:]]*\[hexin\][[:space:]]*$' "$PACMAN_CONF" 2>/dev/null && repo_present=1

if [[ "$repo_present" -eq 1 ]]; then
  echo "[hexin] is already configured in $PACMAN_CONF"
elif [[ "$REPO_DRY_RUN" == "1" || "$SIM" == "1" ]]; then
  echo "would add to $PACMAN_CONF:"
  printf '    [hexin]\n    SigLevel = Optional TrustAll\n    Server = %s\n' "$REPO_URL"
else
  echo "adding [hexin] to $PACMAN_CONF (backup: ${PACMAN_CONF}.hexin-backup)"
  if [[ ! -f "${PACMAN_CONF}.hexin-backup" ]]; then
    as_root cp -a "$PACMAN_CONF" "${PACMAN_CONF}.hexin-backup"
  fi
  printf '\n[hexin]\nSigLevel = Optional TrustAll\nServer = %s\n' "$REPO_URL" |
    as_root tee -a "$PACMAN_CONF" >/dev/null
fi

if [[ "$PACMAN_CONF" == "/etc/pacman.conf" && "$REPO_DRY_RUN" != "1" && "$SIM" != "1" ]]; then
  echo "syncing the Hexin database…"
  if ! as_root pacman -Sy --noconfirm; then
    echo "sync failed; retrying once (the GitHub cache may be refreshing)…"
    sleep 5
    as_root pacman -Sy --noconfirm
  fi
else
  run_sim "pacman -Sy --noconfirm   # synced"
fi
progress 20

# ── 4. System update ──────────────────────────────────────────────────
if [[ "$HEXIN_UPDATE" == "1" ]]; then
  step "Updating system"
  if [[ "$SIM" == "1" ]]; then
    run_sim "pacman -Syu --noconfirm"
  else
    echo "running full system update (pacman -Syu)..."
    as_root pacman -Syu --noconfirm
  fi
  progress 28
fi

# ── 5. AUR helper ─────────────────────────────────────────────────────
if [[ "$HEXIN_AUR" == "1" ]]; then
  step "AUR helper"
  if [[ "$SIM" == "1" ]]; then
    run_sim "git clone https://aur.archlinux.org/paru-bin.git"
    run_sim "makepkg -si --noconfirm"
  else
    if command -v paru >/dev/null 2>&1 || command -v yay >/dev/null 2>&1; then
      echo "AUR helper already present ($(command -v paru 2>/dev/null || command -v yay))"
    else
      echo "installing paru-bin from AUR..."
      aur_tmp="$(mktemp -d /tmp/hexin-aur.XXXXXX)"
      chown "$HEXIN_USER:$HEXIN_USER" "$aur_tmp"
      sudo -u "$HEXIN_USER" git clone --depth 1 https://aur.archlinux.org/paru-bin.git "$aur_tmp/paru-bin"
      (cd "$aur_tmp/paru-bin" && sudo -u "$HEXIN_USER" makepkg -si --noconfirm)
      rm -rf "$aur_tmp"
    fi
  fi
  # Departure Mono (the default text font) is AUR-only; pull it in when the
  # user opted into AUR packages. Without it Hexin falls back to the
  # installer-provided JetBrainsMono Nerd Font.
  if [[ "$SIM" == "1" ]]; then
    run_sim "paru -S --needed --noconfirm otf-departure-mono"
  else
    aur_helper="$(command -v paru 2>/dev/null || command -v yay 2>/dev/null || true)"
    if [[ -n "$aur_helper" ]]; then
      sudo -u "$HEXIN_USER" "$aur_helper" -S --needed --noconfirm otf-departure-mono ||
        echo "warning: otf-departure-mono failed to install; Hexin falls back to JetBrainsMono Nerd Font"
    else
      echo "warning: no AUR helper found; skipping otf-departure-mono"
    fi
  fi
  progress 36
fi

# ── 6. Installing packages ────────────────────────────────────────────
step "Installing packages"
HEXIN_COMPOSITOR="${HEXIN_COMPOSITOR:-both}"
pkgs=(
  base-devel git networkmanager
  pipewire pipewire-alsa pipewire-pulse wireplumber
  xdg-desktop-portal xdg-desktop-portal-gtk
  xdg-utils polkit gnome-keyring libnotify upower
  wl-clipboard cliphist brightnessctl grim slurp
  ttf-jetbrains-mono-nerd ttf-fantasque-nerd noto-fonts noto-fonts-emoji
  bluez bluez-utils pacman-contrib
  quickshell hexin
  matugen python lua ydotool kitty qt6ct cava
)
case "$HEXIN_COMPOSITOR" in
  both)     pkgs+=(hyprland xdg-desktop-portal-hyprland hypridle hyprpolkitagent hyprsunset hyprpicker niri xwayland-satellite) ;;
  hyprland) pkgs+=(hyprland xdg-desktop-portal-hyprland hypridle hyprpolkitagent hyprsunset hyprpicker) ;;
  niri)     pkgs+=(niri xwayland-satellite) ;;
  *) echo "unknown compositor selection: $HEXIN_COMPOSITOR (expected both|hyprland|niri)" >&2; exit 2 ;;
esac
case "$HEXIN_DESKTOP" in
  full)    pkgs+=(nautilus pavucontrol spotify-launcher gpu-screen-recorder) ;;
  minimal) ;;
  bare)    pkgs=(base-devel git hexin) ;;
  *) echo "unknown desktop profile: $HEXIN_DESKTOP" >&2; exit 2 ;;
esac
if [[ "$HEXIN_THEME" == "1" && "$HEXIN_DESKTOP" != "bare" ]]; then
  pkgs+=(sddm plymouth)
fi

if [[ "$SIM" == "1" ]]; then
  run_sim "pacman -S --needed --noconfirm ${pkgs[*]}"
  n=${#pkgs[@]}; i=0
  for p in "${pkgs[@]}"; do
    i=$((i + 1))
    echo "installing $p ... done"
    progress $((36 + 40 * i / n))
    sleep "$SPEED"
    if [[ "$FAIL" == "1" && $i -eq $((n * 2 / 3)) ]]; then
      echo "error: failed retrieving file '$p' from mirror (simulated)" >&2
      exit 1
    fi
  done
else
  echo "installing packages: ${pkgs[*]}"
  as_root pacman -S --needed --noconfirm "${pkgs[@]}"
  progress 76
fi

# ── 7. Applying configs ───────────────────────────────────────────────
step "Applying configs"
setup_desktop_home() {
  local kitty_dir="$USER_HOME/.config/kitty"
  as_user mkdir -p \
    "$kitty_dir" \
    "$USER_HOME/.local/state/hexin" \
    "$USER_HOME/.local/state/quickshell/user/generated" \
    "$USER_HOME/.config/gtk-3.0" \
    "$USER_HOME/.config/gtk-4.0"
  if [[ ! -f "$kitty_dir/kitty.conf" ]]; then
    printf '# Generated by hexin-shell-installer\ninclude hexin-theme.conf\n' |
      as_user tee "$kitty_dir/kitty.conf" >/dev/null
  elif ! grep -qE '^[[:space:]]*include[[:space:]]+hexin-theme' "$kitty_dir/kitty.conf"; then
    printf '\n# Hexin palette\ninclude hexin-theme.conf\n' |
      as_user tee -a "$kitty_dir/kitty.conf" >/dev/null
  fi
}

case "$HEXIN_CONFIGS" in
  backup)
    if [[ "$SIM" == "1" ]]; then
      run_sim "mkdir -p $USER_HOME/.hexin-backup/\$(date +%F)"
      run_sim "mv $USER_HOME/.config/hypr $USER_HOME/.hexin-backup/\$(date +%F)/"
      run_sim "hexin materialize --force --force-settings --no-reload"
    else
      backup_dest="$USER_HOME/.hexin-backup/$(date +%Y%m%d_%H%M%S)"
      as_user mkdir -p "$backup_dest"
      for d in hypr quickshell/hexin hexin matugen; do
        if [[ -d "$USER_HOME/.config/$d" ]]; then
          echo "backing up ~/.config/$d to $backup_dest/"
          as_user mkdir -p "$(dirname "$backup_dest/$d")"
          as_user cp -a "$USER_HOME/.config/$d" "$backup_dest/$d"
        fi
      done
      # ~/.config/hypr is safely backed up above; move it aside so
      # `hexin materialize` writes the shipped Lua tree non-interactively.
      if [[ -d "$USER_HOME/.config/hypr" ]]; then
        rm -rf -- "$USER_HOME/.config/hypr"
      fi
      if command -v hexin >/dev/null 2>&1; then
        echo "materializing Hexin dotfiles..."
        as_user hexin materialize --force --force-settings --no-reload
      fi
      setup_desktop_home
    fi
    ;;
  merge)
    if [[ "$SIM" == "1" ]]; then
      run_sim "hexin materialize --no-reload"
    else
      if command -v hexin >/dev/null 2>&1; then
        echo "materializing Hexin dotfiles (safe merge)..."
        as_user hexin materialize --no-reload
      fi
      setup_desktop_home
    fi
    ;;
  skip)
    echo "dotfiles left untouched"
    ;;
  *) echo "unknown configs mode: $HEXIN_CONFIGS" >&2; exit 2 ;;
esac
progress 88

# ── 8. Theming ────────────────────────────────────────────────────────
if [[ "$HEXIN_THEME" == "1" ]]; then
  step "Theming"
  if [[ "$SIM" == "1" ]]; then
    run_sim "plymouth-set-default-theme -R hexin   # only when the theme is installed"
    run_sim "install -Dm644 /tmp/hexin-sddm.conf $SDDM_CONF"
  else
    if command -v plymouth-set-default-theme >/dev/null 2>&1 &&
      plymouth-set-default-theme -l 2>/dev/null | grep -qx 'hexin'; then
      if [[ "$PLYMOUTH_REBUILD" == "1" ]]; then
        as_root plymouth-set-default-theme -R hexin
        echo "Plymouth splash set to hexin and the initramfs rebuilt"
      else
        as_root plymouth-set-default-theme hexin
        echo "Plymouth splash set to hexin (initramfs rebuild skipped)"
      fi
    else
      echo "notice: no hexin Plymouth theme installed; keeping the current splash"
    fi

    if [[ -d "$SDDM_DIR" ]] && command -v sddm >/dev/null 2>&1; then
      tmp_conf="$(mktemp)"
      printf '[Theme]\nCurrent=hexin\n' >"$tmp_conf"
      as_root install -d -m 0755 "$(dirname "$SDDM_CONF")"
      as_root install -m 0644 "$tmp_conf" "$SDDM_CONF"
      rm -f "$tmp_conf"
      echo "SDDM greeter set to hexin"
      if ! systemctl is-enabled display-manager.service >/dev/null 2>&1; then
        as_root systemctl enable sddm.service >/dev/null 2>&1 ||
          echo "warning: could not enable sddm.service"
      fi
    elif [[ -d "$SDDM_DIR" ]]; then
      echo "notice: the hexin SDDM theme is installed but sddm is not; skipping the greeter selection"
    fi
  fi
  progress 94
fi

# ── 9. Finishing up & Verification ────────────────────────────────────
step "Finishing up"
if [[ "$SIM" == "1" ]]; then
  run_sim "systemctl enable --now NetworkManager"
  run_sim "systemctl enable --now bluetooth   # when BlueZ is installed"
  run_sim "test -f ~/.config/quickshell/hexin/shell.qml"
  run_sim "test -f ~/.config/hypr/hyprland.lua"
  run_sim "hexin doctor"
else
  # Enable the services a desktop session expects. `enable --now` is
  # idempotent and leaves unrelated units alone.
  if pacman -Q networkmanager >/dev/null 2>&1; then
    as_root systemctl enable --now NetworkManager >/dev/null 2>&1 ||
      echo "warning: could not enable NetworkManager"
  fi
  if pacman -Q bluez >/dev/null 2>&1; then
    as_root systemctl enable --now bluetooth >/dev/null 2>&1 ||
      echo "warning: could not enable bluetooth"
  fi
  if command -v ydotool >/dev/null 2>&1; then
    as_root usermod -aG input "$HEXIN_USER" >/dev/null 2>&1 || true
    if [[ -w "$(dirname "$UINPUT_CONF")" ]] || [[ "$(id -u)" -eq 0 ]]; then
      as_root install -d -m 0755 "$(dirname "$UINPUT_CONF")"
      printf 'uinput\n' | as_root tee "$UINPUT_CONF" >/dev/null || true
    fi
    if [[ -f /usr/lib/systemd/user/ydotool.service ]]; then
      as_user mkdir -p "$USER_HOME/.config/systemd/user/default.target.wants"
      as_user ln -sf /usr/lib/systemd/user/ydotool.service \
        "$USER_HOME/.config/systemd/user/default.target.wants/ydotool.service"
    fi
    if [[ -n "${XDG_RUNTIME_DIR:-}" ]]; then
      as_user systemctl --user enable --now ydotool.service >/dev/null 2>&1 || true
    fi
  fi

  if [[ "$HEXIN_CONFIGS" != "skip" && "$HEXIN_DESKTOP" != "bare" ]]; then
    required_cfgs=(.config/quickshell/hexin/shell.qml .config/hexin/settings.json)
    if [[ "$HEXIN_CONFIGS" == "backup" ]]; then
      required_cfgs+=(.config/hypr/hyprland.lua)
    fi
    missing=0
    for rel in "${required_cfgs[@]}"; do
      if [[ -f "$USER_HOME/$rel" ]]; then
        echo "ok: ~/$rel"
      else
        echo "missing: ~/$rel" >&2
        missing=1
      fi
    done
    if [[ "$missing" -eq 1 ]]; then
      echo "error: the Hexin configs were not laid down; run 'hexin materialize' as $HEXIN_USER" >&2
      exit 1
    fi
  fi

  if command -v hexin >/dev/null 2>&1; then
    echo "running hexin doctor verification..."
    as_user hexin doctor || true
  fi
fi
progress 100
echo "Hexin installation completed successfully"
echo "Log out and choose Hyprland at the login screen; the first start runs the Hexin welcome tour."
