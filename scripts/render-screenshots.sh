#!/usr/bin/env bash
# Rebuild only the README screenshots from the renderer's fictional photo club.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/yapnip-screenshots.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
pages=(home insights history dictionary snippets scratchpad notetaker meeting-summary)
names="$(IFS=,; echo "${pages[*]}")"
swift run yapnip-render "$work" --only "$names"
for page in "${pages[@]}"; do
  for theme in light dark; do
    sips --setProperty format jpeg --setProperty formatOptions 80 \
      "$work/$page-$theme.png" --out "$work/${page%-summary}-$theme.jpg" >/dev/null
  done
done
mkdir -p Assets/Screenshots
cp "$work"/*.jpg Assets/Screenshots/
