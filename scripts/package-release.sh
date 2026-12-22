#!/usr/bin/env bash
# Make a drag-to-Applications disk image without touching an installed copy.
#   --preview    ad-hoc app for testing, never submits anything to Apple
#   --notarize   Developer ID release, submits the signed disk image to Apple
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=app-identity.env
source scripts/app-identity.env

if [[ $# != 1 || ( $1 != --preview && $1 != --notarize ) ]]; then
  echo "Usage: $0 --preview | --notarize" >&2
  exit 2
fi
if [[ $(uname -m) != arm64 ]]; then
  echo "Build the Apple silicon distribution on an Apple silicon Mac outside Rosetta." >&2
  exit 1
fi
mode="$1"
if [[ -e .git ]]; then
  # SwiftPM copies whole resource folders, including files ignored by Git.
  extras="$(git ls-files --others -- Sources/UtterCore/Resources Sources/UtterApp/Resources)"
  if [[ -n "$extras" ]]; then
    echo "Unexpected untracked resources. Package from a clean checkout." >&2
    exit 1
  fi
fi
if [[ $mode == --notarize ]]; then
  : "${UTTER_DEVELOPER_ID:?Set the full Developer ID Application certificate name}"
  : "${UTTER_NOTARY_PROFILE:?Set the notarytool Keychain profile name}"
  if [[ $UTTER_DEVELOPER_ID != "Developer ID Application: "* ]]; then
    echo "A Developer ID Application certificate is required." >&2
    exit 2
  fi
  output=dist
else
  output=dist/preview
  echo "Preview only. This disk image is not notarized and macOS may block it." >&2
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/yapnip-release.XXXXXXXX")"
stage="$work/image"
app="$stage/$APP_NAME.app"
dmg="$work/$APP_NAME.dmg"
trap 'rm -rf "$work"' EXIT
mkdir "$stage"
UTTER_OUTPUT_DIR="$stage" scripts/build-app.sh --ad-hoc
ln -s /Applications "$stage/Applications"
cat > "$stage/Read Me.txt" <<TEXT
$APP_NAME $VERSION for Apple silicon · macOS 26 or later

If upgrading from Utter by itsbakr, quit it and disable its login item first.
The new app offers to copy recognized library files and leaves the original
folder in place. Pending jobs can resume and send audio or text to Groq.
Check your copy before removing anything from the old folder.

Quit any running copy of $APP_NAME. Drag $APP_NAME to Applications, eject this disk,
then open $APP_NAME from Applications. Look for its icon in the menu bar.

Use your own Groq API key in setup or Settings > Models. Dictation sends audio
to Groq. Meeting transcription prefers Apple Speech and can fall back
to Groq. System audio can include other apps. Notes and summaries send
text to Groq. Get consent before recording.
TEXT
if [[ $mode == --preview ]]; then
  printf '\nThis preview is not notarized. macOS may block it.\n' >> "$stage/Read Me.txt"
fi

executable="$app/Contents/MacOS/$APP_NAME"
lipo "$executable" -verify_arch arm64
if LC_ALL=C grep -aqF '/Users/' "$executable"; then
  echo "Found an absolute user path in the release executable." >&2
  exit 1
fi
if [[ $mode == --notarize ]]; then
  codesign --force --sign "$UTTER_DEVELOPER_ID" --options runtime --timestamp \
    --entitlements Packaging/Yapnip.entitlements "$app"
fi
codesign --verify --strict --deep "$app"
hdiutil create -quiet -volname "$APP_NAME" -fs HFS+ -srcfolder "$stage" -format UDZO "$dmg"
if [[ $mode == --notarize ]]; then
  codesign --sign "$UTTER_DEVELOPER_ID" --timestamp "$dmg"
  xcrun notarytool submit "$dmg" --keychain-profile "$UTTER_NOTARY_PROFILE" --wait
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
fi
hdiutil verify -quiet "$dmg"
mkdir -p "$output"
mv "$dmg" "$output/"
(cd "$output" && shasum -a 256 "$APP_NAME.dmg" > "$APP_NAME.dmg.sha256")
echo "Built $output/$APP_NAME.dmg and $output/$APP_NAME.dmg.sha256"
