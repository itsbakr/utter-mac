#!/usr/bin/env bash
# Makes a synthetic two-voice meeting for `yapnip-cli meeting replay`: Ana (You) and Ben (Them) plan a made-up
# neighbourhood book swap in about two minutes. Each turn is spoken into a file with `say -o` (nothing plays aloud
# and no microphone is used), converted to 16 kHz mono with afconvert, and laid on two aligned tracks by a short
# python3 script that uses the standard library only.
#
# Usage: scripts/make-synthetic-meeting.sh [<out-dir>] [--echo] [--me-voice NAME] [--them-voice NAME]
#
# Writes into <out-dir>, the current folder unless given:
#   me.wav      the You track (Ana), 16 kHz mono 16-bit, over a faint noise floor like a quiet room
#   them.wav    the Them track (Ben), as long as me.wav and aligned with it
#   turns.json  every turn's track, speaker, start and end in meeting milliseconds, and its words
#
# --echo adds a copy of Them to the You track, 20 dB down and 120 ms late, as a call on speakers without
# headphones would. The voices default to Samantha for Ana and Daniel for Ben (`say -v '?'` lists them).
#
# Then: yapnip-cli meeting replay --me <out-dir>/me.wav --them <out-dir>/them.wav --expect <out-dir>/turns.json
set -euo pipefail

usage() { echo "usage: scripts/make-synthetic-meeting.sh [<out-dir>] [--echo] [--me-voice NAME] [--them-voice NAME]" >&2; }

OUT=""
ECHO=0
ME_VOICE="Samantha"
THEM_VOICE="Daniel"
while [ $# -gt 0 ]; do
  case "$1" in
    --echo) ECHO=1 ;;
    --me-voice) ME_VOICE="${2:?--me-voice needs a voice}"; shift ;;
    --them-voice) THEM_VOICE="${2:?--them-voice needs a voice}"; shift ;;
    -*) usage; exit 2 ;;
    *)
      [ -z "$OUT" ] || { usage; exit 2; }
      OUT="$1"
      ;;
  esac
  shift
done
OUT="${OUT:-.}"

# track|speaker|words. A made-up meeting: every name, place and plan in it is invented.
TURNS=(
  "me|Ana|Morning Ben, thanks for making time. I wanted to plan the Riverside Book Swap for next month."
  "them|Ben|Morning Ana, happy to. Last spring we held it in the park, and the rain nearly ruined half the books."
  "me|Ana|Right, so this time I think we should move it indoors. The community hall on Elm Street has the space."
  "them|Ben|The community hall works for me. As far as I know, their Saturdays are free until the end of the month."
  "me|Ana|Great. Let's go with Saturday the twentieth, from ten in the morning until two in the afternoon."
  "them|Ben|Ten to two sounds good. I can call the hall tomorrow morning and book it before anyone else does."
  "me|Ana|Perfect, so you book the hall. I will design the flyers and print them by Friday."
  "them|Ben|How many flyers are you thinking? Last time we printed two hundred and ran out by Wednesday."
  "me|Ana|Let's print three hundred, then, and leave a stack at the library and at the corner cafe."
  "them|Ben|Good idea. The cafe owner already asked me when the next swap is happening."
  "me|Ana|One thing we never settled is whether we take magazines, or only books."
  "them|Ben|Magazines pile up fast and nobody takes them home. I would rather keep it to books."
  "me|Ana|I'm not so sure, some people love the cooking magazines. Let's leave that open and ask the volunteers."
  "them|Ben|Fair enough. We also need tables. The hall has twelve, which should be plenty."
  "me|Ana|Twelve is enough. Can we sort them by genre this year, with fiction on one side and children's books on the other?"
  "them|Ben|Yes, and one table just for cookbooks, since those always go first."
  "me|Ana|Lovely. So, to recap: Saturday the twentieth at the community hall. You book it, and I print the flyers by Friday."
  "them|Ben|And the magazine question goes to the volunteers. I will send everyone a note tonight."
  "me|Ana|Thanks, Ben. Talk soon."
  "them|Ben|Bye, Ana."
)

for tool in say afconvert python3; do
  command -v "$tool" >/dev/null || { echo "$tool not found" >&2; exit 1; }
done
mkdir -p "$OUT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

index=0
for turn in "${TURNS[@]}"; do
  IFS='|' read -r track speaker words <<<"$turn"
  if [ "$track" = "me" ]; then voice="$ME_VOICE"; else voice="$THEM_VOICE"; fi
  say -v "$voice" -o "$WORK/$index.aiff" "$words"
  afconvert -f WAVE -d LEI16@16000 -c 1 "$WORK/$index.aiff" "$WORK/$index.wav"
  printf '%s\t%s\t%s\t%s\n' "$index" "$track" "$speaker" "$words" >>"$WORK/turns.tsv"
  index=$((index + 1))
done

python3 -I - "$WORK" "$OUT" "$ECHO" <<'PY'
"""Lays the spoken turns on two aligned 16 kHz tracks and writes the turn times."""
import array
import json
import os
import random
import sys
import wave

work, out, echo = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
RATE = 16_000
PER_MS = RATE // 1_000
LEAD_MS = 1_000           # silence before the first turn
TAIL_MS = 1_000           # and after the last
GAPS_MS = [500, 900, 1_300, 700, 1_500, 1_100]
EDGE = 300                # samples under this (about -40 dBFS) at either end of a turn are trimmed
ECHO_DELAY = 120 * PER_MS
ECHO_GAIN = 0.1           # 20 dB down
NOISE = 32                # uniform noise of about -65 dBFS RMS on the You track

def read(path):
    with wave.open(path, "rb") as source:
        assert source.getframerate() == RATE and source.getnchannels() == 1 and source.getsampwidth() == 2
        samples = array.array("h", source.readframes(source.getnframes()))
    if sys.byteorder == "big":
        samples.byteswap()
    loud = [i for i, value in enumerate(samples) if abs(value) > EDGE]
    if not loud:
        return samples
    # 10 ms kept on either side of the first and last loud sample.
    return samples[max(0, loud[0] - 10 * PER_MS):loud[-1] + 10 * PER_MS]

turns = []
with open(os.path.join(work, "turns.tsv"), encoding="utf-8") as table:
    for row in table:
        index, track, speaker, words = row.rstrip("\n").split("\t")
        turns.append({"index": int(index), "track": track, "speaker": speaker, "text": words})

placed = []
at_ms = LEAD_MS
for number, turn in enumerate(turns):
    samples = read(os.path.join(work, f"{turn['index']}.wav"))
    length_ms = len(samples) // PER_MS
    placed.append((turn, at_ms, samples))
    at_ms += length_ms + (GAPS_MS[number % len(GAPS_MS)] if number < len(turns) - 1 else 0)
duration_ms = at_ms + TAIL_MS
count = duration_ms * PER_MS

tracks = {"me": [0] * count, "them": [0] * count}
for turn, start_ms, samples in placed:
    lane = tracks[turn["track"]]
    start = start_ms * PER_MS
    for offset, value in enumerate(samples):
        lane[start + offset] += value

me = tracks["me"]
if echo:
    them = tracks["them"]
    for i in range(ECHO_DELAY, count):
        me[i] += them[i - ECHO_DELAY] * ECHO_GAIN
noise = random.Random(20)
for i in range(count):
    me[i] += noise.randint(-NOISE, NOISE)

def write(path, values):
    samples = array.array("h", (max(-32_768, min(32_767, int(round(v)))) for v in values))
    if sys.byteorder == "big":
        samples.byteswap()
    with wave.open(path, "wb") as target:
        target.setnchannels(1)
        target.setsampwidth(2)
        target.setframerate(RATE)
        target.writeframes(samples.tobytes())

write(os.path.join(out, "me.wav"), me)
write(os.path.join(out, "them.wav"), tracks["them"])
expected = {
    "durationMs": duration_ms,
    "echo": echo,
    "turns": [
        {"track": turn["track"], "speaker": turn["speaker"], "startMs": start_ms,
         "endMs": start_ms + len(samples) // PER_MS, "text": turn["text"]}
        for turn, start_ms, samples in placed
    ],
}
with open(os.path.join(out, "turns.json"), "w", encoding="utf-8") as target:
    json.dump(expected, target, indent=2)
    target.write("\n")
minutes, seconds = divmod(round(duration_ms / 1_000), 60)
print(f"{os.path.abspath(out)}: me.wav and them.wav, {minutes}:{seconds:02d} with {len(turns)} turns"
      + (", Them echoed on You" if echo else "") + "; turns.json has the turn times")
PY
