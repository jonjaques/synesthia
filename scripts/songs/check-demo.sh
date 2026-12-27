#!/bin/bash
#
# Lets Music Understanding listen to the Demo Track and says whether it hears what
# make_demo_loop.py wrote down. `make demo-track` runs it on what it has just made.
#
# `make test` compares the file with the same truth, without Music Understanding. This is the
# other half: a song can be right and still be hard to follow.
#
# Usage: scripts/songs/check-demo.sh
#
# uv fetches the NumPy. The first run on a new macOS takes 20 seconds longer, because it
# prepares the models then.

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=$root/build/songs
song=$root/Synesthia/Resources/DemoLoop.m4a

mkdir -p "$work"
swiftc -O -parse-as-library -target arm64-apple-macos27.0 "$here/analyze.swift" -o "$work/analyze"
# The scripts read WAV, so they get the AAC back as one. It begins on the same sample.
afconvert -f WAVE -d LEI16 "$song" "$work/demo-heard.wav"
"$work/analyze" "$song" >"$work/demo-analysis.json"
"$work/analyze" "$song" 16 1 >"$work/demo-readings.json"
uv run --quiet --no-project --with numpy python "$here/check_demo.py" "$work/demo-heard.wav" \
    "$work/demo-analysis.json" "$work/demo-readings.json" "$root/SynesthiaTests/Songs/demo-truth.json"
