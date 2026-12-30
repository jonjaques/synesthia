#!/bin/bash
# Builds the sketches and the analysis tool into build/sketches. The first time, it also puts the three
# test songs there, with what the app would know about each on a first play.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
tool=$root/scripts/visualizers
songs=$root/SynesthiaTests/Songs
out=$root/build/sketches
mkdir -p "$out"
sdk=$(xcrun --sdk macosx --show-sdk-path)
target=arm64-apple-macos27.0

# Absolute paths, because the program finds its shaders next to its own source.
swiftc -O -swift-version 6 -default-isolation MainActor -target $target -sdk "$sdk" \
    "$here"/{main,Kit,Song,Sketches}.swift "$tool"/{Beat,Flash,Filters}.swift \
    "$root/Synesthia/Audio/AudioAnalyzer.swift" -o "$out/sketches" &
swiftc -O -parse-as-library -target $target -sdk "$sdk" \
    "$root/scripts/songs/analyze.swift" -o "$out/analyze" &
wait %1 && wait %2

if [ ! -f "$out/waltz-first.json" ]; then
    for song in house drum-and-bass waltz; do
        afconvert -f WAVE -d LEI16 "$songs/$song.m4a" "$out/$song.wav"
        cp "$songs/$song"-{truth,readings,first}.json "$out"
    done
fi
echo "$out"
