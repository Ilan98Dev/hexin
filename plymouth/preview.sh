#!/usr/bin/env bash
# Render a 1920x1080 mock of the Plymouth theme for the README.
# Requires ImageMagick. Usage: ./plymouth/preview.sh
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
THEME="$ROOT/hexin"
OUT="$ROOT/preview.png"
BOOT_OUT="$ROOT/preview-boot.png"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/hexin-preview.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

magick -size 1920x1080 gradient:'#0B0A0E-#070609' "$TMP/base.png"

# Hexin geometry mirrors hexin.script for a 1920x1080 screen.
logo_h=150
logo_w=$(magick identify -format '%[fx:int(150*292/328)]' "$THEME/logo.png")
logo_y=327
glow_size=435
glow_x=$(( (1920 - glow_size) / 2 ))
glow_y=$(( logo_y + logo_h / 2 - glow_size / 2 ))
magick "$THEME/glow.png" -resize "${glow_size}x${glow_size}" \
  -channel A -evaluate multiply 0.55 +channel "$TMP/glow.png"
magick "$THEME/logo.png" -resize "x${logo_h}" "$TMP/logo.png"
magick "$THEME/wordmark.png" -resize x24 "$TMP/word.png"

# Field geometry.
field_w=560
field_h=76
field_x=$(( (1920 - field_w) / 2 ))
field_y=648
lock_h=22
lock_w=$(( lock_h * 33 / 38 ))
label_h=15
label_w=$(( label_h * 406 / 20 ))
placeholder_h=15
bullet_h=15
bullet_unit=15
caret_h=22

compose() {
  local base=$1 overlay=$2 x=$3 y=$4 out=$5
  magick "$base" "$overlay" -gravity northwest -geometry "+${x}+${y}" \
    -compose over -composite "$out"
}

cp "$TMP/base.png" "$TMP/password.png"
compose "$TMP/password.png" "$TMP/glow.png" "$glow_x" "$glow_y" "$TMP/password.png"
compose "$TMP/password.png" "$TMP/logo.png" $(( (1920 - logo_w) / 2 )) "$logo_y" "$TMP/password.png"
compose "$TMP/password.png" "$TMP/word.png" $(( (1920 - 130) / 2 )) $(( logo_y + logo_h + 25 )) "$TMP/password.png"
magick "$THEME/label.png" -resize "x${label_h}" "$TMP/label.png"
compose "$TMP/password.png" "$TMP/label.png" $(( (1920 - label_w) / 2 )) $(( field_y - label_h - 15 )) "$TMP/password.png"
compose "$TMP/password.png" "$THEME/field.png" "$field_x" "$field_y" "$TMP/password.png"
magick "$THEME/lock.png" -resize "x${lock_h}" "$TMP/lock.png"
compose "$TMP/password.png" "$TMP/lock.png" $(( field_x + 25 )) $(( field_y + (field_h - lock_h) / 2 )) "$TMP/password.png"

magick "$THEME/bullets.png" -crop "105x16+0+0" +repage -resize "x${bullet_h}" "$TMP/bullets.png"
compose "$TMP/password.png" "$TMP/bullets.png" $(( field_x + (field_w - 7 * bullet_unit) / 2 )) $(( field_y + (field_h - bullet_h) / 2 )) "$TMP/password.png"
magick "$THEME/caret.png" -resize "2x${caret_h}" "$TMP/caret.png"
compose "$TMP/password.png" "$TMP/caret.png" $(( field_x + (field_w + 7 * bullet_unit) / 2 + 3 )) $(( field_y + (field_h - caret_h) / 2 )) "$TMP/password.png"

bar_w=560
bar_x=$(( (1920 - bar_w) / 2 ))
bar_y=$(( 1080 - 62 ))
magick "$THEME/progress-bg.png" -resize "${bar_w}x10" "$TMP/bar-bg.png"
magick "$THEME/progress-fill.png" -resize "322x6" "$TMP/bar-fill.png"
compose "$TMP/password.png" "$TMP/bar-bg.png" "$bar_x" "$bar_y" "$TMP/password.png"
compose "$TMP/password.png" "$TMP/bar-fill.png" $(( bar_x + 2 )) $(( bar_y + 2 )) "$TMP/password.png"

cp "$TMP/password.png" "$OUT"

# Normal boot: no password field, mark centred again.
cp "$TMP/base.png" "$TMP/boot.png"
logo_y=357
glow_y=$(( logo_y + logo_h / 2 - glow_size / 2 ))
compose "$TMP/boot.png" "$TMP/glow.png" "$glow_x" "$glow_y" "$TMP/boot.png"
compose "$TMP/boot.png" "$TMP/logo.png" $(( (1920 - logo_w) / 2 )) "$logo_y" "$TMP/boot.png"
compose "$TMP/boot.png" "$TMP/word.png" $(( (1920 - 130) / 2 )) $(( logo_y + logo_h + 25 )) "$TMP/boot.png"
compose "$TMP/boot.png" "$TMP/bar-bg.png" "$bar_x" "$bar_y" "$TMP/boot.png"
compose "$TMP/boot.png" "$TMP/bar-fill.png" $(( bar_x + 2 )) $(( bar_y + 2 )) "$TMP/boot.png"
cp "$TMP/boot.png" "$BOOT_OUT"

echo "wrote $OUT and $BOOT_OUT"
