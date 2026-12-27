#!/bin/bash
#
# Writes the Song Map that the app brings along for its Demo Track, and says whether it is right.
# So whoever starts Synesthia for the first time doesn't wait for one, and the first Drop is seen
# coming. `make demo-track` runs this on the song that it has just made. By itself it is for new
# rules in SongMapper, when `SongMap.version` has gone up, or for a macOS that hears the song
# differently.
#
#   Synesthia/Resources/DemoLoop.songmap      the map, as the app's own SongMapper makes it of the
#                                             finished AAC
#   SynesthiaTests/Songs/demo-analysis.json   what Music Understanding said, so that a test can make
#                                             the map again and notice an old one
#
# check_demo.py holds the map against what make_demo_loop.py wrote down. Nothing is written that
# isn't right: then the song or the analysis has to change, and never the map by hand. It also
# asks for Readings of the song, because the app holds them against its map, and because a song
# should be easy to follow without one.
#
# Usage: scripts/songs/demo-map.sh        (or: make demo-map)
#
# uv fetches the NumPy. It takes half a minute, and as long again on a new macOS, which prepares
# its models first.

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=$root/build/songs
song=$root/Synesthia/Resources/DemoLoop.m4a

mkdir -p "$work"
"$here/song-map.sh" --analysis "$work" --map "$work" "$song"
swiftc -O -parse-as-library -target arm64-apple-macos27.0 "$here/analyze.swift" -o "$work/analyze"
# The scripts read WAV, so they get the AAC back as one. It begins on the same sample.
afconvert -f WAVE -d LEI16 "$song" "$work/demo-heard.wav"
"$work/analyze" "$song" 16 1 >"$work/demo-readings.json"
uv run --quiet --no-project --with numpy python "$here/check_demo.py" "$work/demo-heard.wav" \
    "$work/DemoLoop.songmap" "$work/demo-readings.json" "$root/SynesthiaTests/Songs/demo-truth.json"
cp "$work/DemoLoop.songmap" "$root/Synesthia/Resources/DemoLoop.songmap"
cp "$work/DemoLoop-analysis.json" "$root/SynesthiaTests/Songs/demo-analysis.json"
echo "wrote Synesthia/Resources/DemoLoop.songmap, $(stat -f %z "$work/DemoLoop.songmap") bytes"
