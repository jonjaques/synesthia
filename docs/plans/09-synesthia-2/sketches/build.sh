#!/bin/bash
# Builds the sketches and the analysis tool into build/sketches. The first time, it also writes three
# songs there and listens to each as the app would on a first play. uv fetches the NumPy for that.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
clock=$here/../clock
out=$root/build/sketches
python="uv run --quiet --no-project --with numpy python"
mkdir -p "$out"
sdk=$(xcrun --sdk macosx --show-sdk-path)
target=arm64-apple-macos27.0

# Absolute paths, because the program finds its shaders next to its own source.
swiftc -O -swift-version 6 -default-isolation MainActor -target $target -sdk "$sdk" \
    "$here"/{main,Kit,Song,Sketches,Beat,Flash}.swift \
    "$root/Synesthia/Audio/AudioAnalyzer.swift" -o "$out/sketches" &
swiftc -O -parse-as-library -target $target -sdk "$sdk" "$clock/analyze.swift" -o "$out/analyze" &
wait %1 && wait %2

if [ ! -f "$out/waltz-first.json" ]; then
    $python "$clock/songs.py" "$out"
    for song in house drum-and-bass waltz; do
        "$out/analyze" "$out/$song.wav" 16 1 >"$out/$song-readings.json"
        $python "$clock/first_play.py" "$out/$song.wav" "$out/$song-readings.json" "$out/$song-first.json"
    done
fi
echo "$out"
