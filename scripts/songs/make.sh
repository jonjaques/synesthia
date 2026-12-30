#!/bin/bash
#
# Writes the four test songs and everything that lies next to them into
# SynesthiaTests/Songs. Nothing needs this until a song changes, or until an update of macOS
# makes Music Understanding hear them differently and you want that.
#
#   <song>.m4a             what songs.py wrote, as AAC. This is the sound that everybody gets.
#   <song>-truth.json      its beats, bar lines and Drops, in seconds
#   <song>-readings.json   what Music Understanding says about the last 16 seconds, every second
#   <song>-first.json      what first_play.py makes of those, 60 times a second
#   <song>-analysis.json   what Music Understanding says about all of it, which the Song Map is made of
#
# The readings are different every time, by up to a quarter of a millisecond, and so is what
# comes of them. Commit all of a song's files together.
#
# Usage: scripts/songs/make.sh [<song>...]        (or: make test-songs, which is all of them)
#
# uv fetches the NumPy. The first run on a new macOS takes 20 seconds longer, because it
# prepares the models then.

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=$root/build/songs
songs=$root/SynesthiaTests/Songs
python() { uv run --quiet --no-project --with numpy python "$@"; }

mkdir -p "$work" "$songs"
swiftc -O -parse-as-library -target arm64-apple-macos27.0 "$here/analyze.swift" -o "$work/analyze"
python "$here/songs.py" "$work"
[ $# -gt 0 ] || set -- house drum-and-bass waltz stereo
for song in "$@"; do
    afconvert -f m4af -d aac -b 128000 -q 127 -s 0 "$work/$song.wav" "$songs/$song.m4a"
    cp "$work/$song-truth.json" "$songs/$song-truth.json"
    # The scripts read WAV, so they get the AAC back as one. It begins on the same sample.
    afconvert -f WAVE -d LEI16 "$songs/$song.m4a" "$work/$song-heard.wav"
    "$work/analyze" "$songs/$song.m4a" 16 1 >"$songs/$song-readings.json"
    echo "$song"
    python "$here/first_play.py" "$work/$song-heard.wav" \
        "$songs/$song-readings.json" "$songs/$song-first.json"
    python "$here/score.py" "$songs/$song-readings.json" "$songs/$song-truth.json"
    "$here/song-map.sh" --analysis "$songs" "$songs/$song.m4a"
done
