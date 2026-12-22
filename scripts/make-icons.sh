#!/usr/bin/env bash
# Renders every brand asset from the SVG sources in Assets/Brand (see Assets/Brand/README.md).
#
# Usage: scripts/make-icons.sh
#
# Writes:
#   Packaging/AppIcon.icns                                 app icon, 16 pt to 512 pt (32 to 1024 px)
#   Sources/UtterApp/Resources/MenuBarIcon[@2x].png        menu bar template, idle
#   Sources/UtterApp/Resources/MenuBarIconListening[@2x].png  menu bar template, listening
#   Assets/Brand/yapnip-icon-1024.png                       full-size icon for docs and listings
#   Assets/Brand/banner.png, banner-dark.png               README banners (2560 x 800)
#
# Needs rsvg-convert (brew install librsvg) and iconutil (ships with macOS).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BRAND="Assets/Brand"
RESOURCES="Sources/UtterApp/Resources"

if ! command -v rsvg-convert >/dev/null; then
  echo "rsvg-convert not found. Install it with: brew install librsvg" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# render <svg> <width> <height> <png>
render() { rsvg-convert --width "$2" --height "$3" "$1" --output "$4"; }

# App icon. 16 pt @2x comes from the pixel-fitted 32 px master; 32 pt @2x and up from the 1024 master.
# The 16 pt and 32 pt @1x slots stay empty on purpose: macOS 26 draws any icon that has them inside a
# grey squircle container at those sizes, while without them it scales a larger image down cleanly.
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
render "$BRAND/yapnip-icon-32.svg" 32 32 "$ICONSET/icon_16x16@2x.png"
render "$BRAND/yapnip-icon.svg" 64 64 "$ICONSET/icon_32x32@2x.png"
for size in 128 256 512; do
  render "$BRAND/yapnip-icon.svg" "$size" "$size" "$ICONSET/icon_${size}x${size}.png"
  render "$BRAND/yapnip-icon.svg" $((size * 2)) $((size * 2)) "$ICONSET/icon_${size}x${size}@2x.png"
done
iconutil --convert icns "$ICONSET" --output Packaging/AppIcon.icns
render "$BRAND/yapnip-icon.svg" 1024 1024 "$BRAND/yapnip-icon-1024.png"

# Menu bar templates: the pixel-fitted drawing at @1x, the vector drawing at @2x.
mkdir -p "$RESOURCES"
render "$BRAND/yapnip-menubar-1x.svg" 18 18 "$RESOURCES/MenuBarIcon.png"
render "$BRAND/yapnip-menubar.svg" 36 36 "$RESOURCES/MenuBarIcon@2x.png"
render "$BRAND/yapnip-menubar-listening-1x.svg" 18 18 "$RESOURCES/MenuBarIconListening.png"
render "$BRAND/yapnip-menubar-listening.svg" 36 36 "$RESOURCES/MenuBarIconListening@2x.png"

# README banners at 2x. They reference yapnip-icon.svg, so render them from inside Assets/Brand.
(cd "$BRAND" && render banner.svg 2560 800 banner.png && render banner-dark.svg 2560 800 banner-dark.png)

echo "Rendered Packaging/AppIcon.icns, the menu bar templates in $RESOURCES and the PNGs in $BRAND."
