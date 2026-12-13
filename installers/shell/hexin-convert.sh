#!/usr/bin/env bash
# =====================================================================
#  hexin-convert.sh — backend for hexin-convert.
#
#  Converts an existing Arch Linux install to Hexin:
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
      echo "error: sudo needs a password. Run the converter with sudo, or run 'sudo -v' first." >&2
      return 1
    fi
    sudo -n "$@"
  else
    echo "error: root is required to edit $PACMAN_CONF (no sudo found)" >&2
    return 1
  fi
}

USER_HOME="$(getent passwd "$HEXIN_USER" 2>/dev/null | cut -d: -f6 || true)"
if [[ -z "$USER_HOME" ]]; then
  USER_HOME="/home/$HEXIN_USER"
fi

if [[ "$SIM" == "1" ]]; then
  echo "[sim] running conversion simulation"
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
elif [[ "$REPO_DRY_RUN" == "1" ]]; then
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
  progress 36
fi

# ── 6. Installing packages ────────────────────────────────────────────
step "Installing packages"
pkgs=(base-devel git networkmanager pipewire wireplumber)
case "$HEXIN_DESKTOP" in
  full)    pkgs+=(hyprland quickshell hexin brightnessctl wl-clipboard grim slurp foot kitty polkit-gnome xdg-utils ydotool) ;;
  minimal) pkgs+=(hyprland quickshell hexin wl-clipboard kitty polkit-gnome) ;;
  bare)    pkgs=(base-devel git hexin) ;;
  *) echo "unknown desktop profile: $HEXIN_DESKTOP" >&2; exit 2 ;;
esac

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
case "$HEXIN_CONFIGS" in
  backup)
    if [[ "$SIM" == "1" ]]; then
      run_sim "mkdir -p $USER_HOME/.hexin-backup/\$(date +%F)"
      run_sim "mv $USER_HOME/.config/hypr $USER_HOME/.hexin-backup/\$(date +%F)/"
      run_sim "hexin materialize --force-settings"
    else
      backup_dest="$USER_HOME/.hexin-backup/$(date +%Y%m%d_%H%M%S)"
      sudo -u "$HEXIN_USER" mkdir -p "$backup_dest"
      for d in hypr quickshell/hexin hexin; do
        if [[ -d "$USER_HOME/.config/$d" ]]; then
          echo "backing up ~/.config/$d to $backup_dest/"
          sudo -u "$HEXIN_USER" mkdir -p "$(dirname "$backup_dest/$d")"
          sudo -u "$HEXIN_USER" cp -a "$USER_HOME/.config/$d" "$backup_dest/$d"
        fi
      done
      if command -v hexin >/dev/null 2>&1; then
        echo "materializing Hexin dotfiles..."
        sudo -u "$HEXIN_USER" hexin materialize --force-settings
      fi
    fi
    ;;
  merge)
    if [[ "$SIM" == "1" ]]; then
      run_sim "hexin materialize"
    else
      if command -v hexin >/dev/null 2>&1; then
        echo "materializing Hexin dotfiles (safe merge)..."
        sudo -u "$HEXIN_USER" hexin materialize
      fi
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
    run_sim "install -Dm644 /tmp/hexin-sddm.conf /etc/sddm.conf.d/hexin-theme.conf"
  else
    if command -v plymouth-set-default-theme >/dev/null 2>&1 &&
      plymouth-set-default-theme -l 2>/dev/null | grep -qx 'hexin'; then
      as_root plymouth-set-default-theme -R hexin
      echo "Plymouth splash set to hexin and the initramfs rebuilt"
    else
      echo "notice: no hexin Plymouth theme installed; keeping the current splash"
    fi

    if [[ -d /usr/share/sddm/themes/hexin ]] && command -v sddm >/dev/null 2>&1; then
      tmp_conf="$(mktemp)"
      printf '[Theme]\nCurrent=hexin\n' >"$tmp_conf"
      as_root install -d -m 0755 /etc/sddm.conf.d
      as_root install -m 0644 "$tmp_conf" /etc/sddm.conf.d/hexin-theme.conf
      rm -f "$tmp_conf"
      echo "SDDM greeter set to hexin"
    elif [[ -d /usr/share/sddm/themes/hexin ]]; then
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

  if [[ "$HEXIN_CONFIGS" != "skip" ]]; then
    missing=0
    for rel in .config/quickshell/hexin/shell.qml .config/hypr/hyprland.lua .config/hexin/settings.json; do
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
    sudo -u "$HEXIN_USER" hexin doctor || true
  fi
fi
progress 100
echo "Hexin conversion completed successfully"
echo "Log out and choose Hyprland at the login screen; the first start runs the Hexin welcome tour."
