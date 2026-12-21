#!/usr/bin/env bash
# Builds dist/<APP_NAME>.app from the SwiftPM products and signs it.
#
# Usage: scripts/build-app.sh [--debug] [--install] [--open] [--ad-hoc]
#   --debug    debug build (enables the DEBUG-only "Import from .env" key import)
#   --install  copy the app to ~/Applications (grant permissions to that copy)
#   --open     launch the installed copy, or dist/<APP_NAME>.app without --install (both quit a running copy first)
#   --ad-hoc   skip the local signing identity when staging a distribution
#
# Environment: UTTER_SCRATCH (SwiftPM scratch path, default .build),
#              UTTER_OUTPUT_DIR (app destination, default dist),
#              DEVELOPER_DIR (defaults to Xcode-beta in /Applications or ~/Downloads, then xcode-select).
# Never uses sudo and never creates a signing identity (see scripts/make-signing-identity.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
# shellcheck source=app-identity.env
source scripts/app-identity.env
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  for xcode in /Applications/Xcode-beta.app "$HOME/Downloads/Xcode-beta.app"; do
    if [[ -d "$xcode/Contents/Developer" ]]; then
      export DEVELOPER_DIR="$xcode/Contents/Developer"
      break
    fi
  done
fi
SCRATCH="${UTTER_SCRATCH:-.build}"

CONFIG=release
INSTALL=0
OPEN=0
AD_HOC=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --install) INSTALL=1 ;;
    --open) OPEN=1 ;;
    --ad-hoc) AD_HOC=1 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

swift build -c "$CONFIG" --scratch-path "$SCRATCH" --product Utter
# This toolchain puts products in <scratch>/out/Products/<Config>, so always ask SwiftPM.
BIN="$(swift build -c "$CONFIG" --scratch-path "$SCRATCH" --show-bin-path)"

APP="${UTTER_OUTPUT_DIR:-dist}/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Utter" "$APP/Contents/MacOS/$APP_NAME"
# Release builds drop local symbols (about half the executable); signing below re-seals the binary.
if [[ $CONFIG == release ]]; then xcrun strip -x "$APP/Contents/MacOS/$APP_NAME" 2>/dev/null; fi
# Bundle.module looks for the resource bundles in Contents/Resources.
cp -R "$BIN/Utter_UtterCore.bundle" "$BIN/Utter_UtterApp.bundle" "$APP/Contents/Resources/"
# SwiftPM derives resource identifiers from the checkout folder. Keep workspace names out of the app.
for module in UtterCore UtterApp; do
  plutil -replace CFBundleIdentifier -string "$BUNDLE_ID.$module.resources" \
    "$APP/Contents/Resources/Utter_$module.bundle/Contents/Info.plist"
done
# Include third-party license texts in the distribution before signing.
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
# App icon, rendered from Assets/Brand by scripts/make-icons.sh (Info.plist names it in CFBundleIconFile).
cp Packaging/AppIcon.icns "$APP/Contents/Resources/"

sed -e "s|__APP_NAME__|$APP_NAME|g" \
    -e "s|__BUNDLE_ID__|$BUNDLE_ID|g" \
    -e "s|__VERSION__|$VERSION|g" \
    -e "s|__BUILD__|$BUILD|g" \
    Packaging/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"

# No -v: an untrusted self-signed identity is still listed and still signs.
HASH=""
if [[ $AD_HOC == 0 ]]; then
  HASH="$(security find-identity -p codesigning 2>/dev/null \
    | awk -v n="\"$SIGN_IDENTITY_NAME\"" 'index($0, n) {print $2; exit}' || true)"
fi
if [[ -n "$HASH" ]]; then
  codesign --force --sign "$HASH" --identifier "$BUNDLE_ID" --timestamp=none "$APP"
  echo "Signed with '$SIGN_IDENTITY_NAME'."
else
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
  if [[ $AD_HOC == 0 ]]; then
    echo "NOTE: no '$SIGN_IDENTITY_NAME' identity, so the app is ad-hoc signed. Accessibility and Microphone grants reset on every rebuild. Run scripts/make-signing-identity.sh once to fix that."
  fi
fi
codesign --verify --strict "$APP"

EXE_BYTES="$(stat -f %z "$APP/Contents/MacOS/$APP_NAME")"
APP_SIZE="$(du -sh "$APP" | awk '{print $1}')"
echo "Built $APP ($CONFIG): executable $EXE_BYTES bytes, bundle $APP_SIZE."

INSTALLED="$HOME/Applications/$APP_NAME.app"
EXE_PATTERN="/$APP_NAME.app/Contents/MacOS/$APP_NAME"

# Two running copies would both record and paste every take, so any copy (installed or dist) quits first.
# AppleScript needs Automation permission; pkill is the fallback.
quit_running() {
  pgrep -f "$EXE_PATTERN" >/dev/null || return 0
  osascript -e "if application id \"$BUNDLE_ID\" is running then tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 30); do
    pgrep -f "$EXE_PATTERN" >/dev/null || return 0
    sleep 0.1
  done
  pkill -TERM -f "$EXE_PATTERN" 2>/dev/null || true
  for _ in $(seq 30); do
    pgrep -f "$EXE_PATTERN" >/dev/null || return 0
    sleep 0.1
  done
  echo "NOTE: a running $APP_NAME did not quit." >&2
}

if [[ $INSTALL == 1 || $OPEN == 1 ]]; then quit_running; fi

if [[ $INSTALL == 1 ]]; then
  mkdir -p "$HOME/Applications"
  # Replace rather than merge, so no stale file breaks the code signature seal.
  rm -rf "$INSTALLED"
  ditto "$APP" "$INSTALLED"
  echo "Installed $INSTALLED. Grant Accessibility and Microphone to this copy: a stable path keeps the grants and the login item."
fi

if [[ $OPEN == 1 ]]; then
  if [[ $INSTALL == 1 ]]; then open "$INSTALLED"; else open "$APP"; fi
fi
