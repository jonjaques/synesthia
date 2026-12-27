#!/bin/bash
#
# Has the app's own Beat Clock listen to the three test songs, with Music Understanding
# answering, and prints how well it did. The tests do the same with stored Readings. So this is
# what notices when an update of macOS hears the songs differently.
#
# It compiles the clock out of the app's sources and without the app, and again when one of them,
# the compiler or its flags have changed. score.py would need uv, and would judge the Python that the app's clock was
# made from. This one judges what people get.
#
# Usage: scripts/songs/score-clock.sh [--build-only] [<song>...]        (or: make score-clock ARGS=<song>)
#
# The exit code is 1 when a song has less than 95%.
#
# It takes about 15 seconds, and half a minute more after an update of macOS, which prepares its
# models first.

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
app=$root/Synesthia
out=$root/build/songs
tool=$out/score-clock

sources=(
    "$app/Song/BeatClock.swift"
    "$app/Song/Reading.swift"
    "$app/Song/SongSound.swift"
    "$app/Song/SongListener.swift"
    "$root/SynesthiaTests/SongJudge.swift"
    "$root/SynesthiaTests/SongPlay.swift"
    "$here/score-clock.swift"
)

# As the project sets them, so that the app's files compile as they do there.
flags=(
    -O -wmo -parse-as-library -swift-version 6 -default-isolation MainActor
    -enable-upcoming-feature InferIsolatedConformances
    -enable-upcoming-feature NonisolatedNonsendingByDefault
    -enable-upcoming-feature MemberImportVisibility
    -target arm64-apple-macos27.0 -module-name ScoreClock
)

# What the tool was made of. Not by date: a file that is put back can be older than what was made
# of the one in between, and another Xcode doesn't touch any of them.
stamp=$(xcrun swiftc --version 2>&1; echo "${flags[*]}"; md5 -r "${sources[@]}")
if [ ! -x "$tool" ] || [ "$stamp" != "$(cat "$tool.stamp" 2>/dev/null)" ]; then
    mkdir -p "$out"
    rm -f "$tool.stamp"
    xcrun swiftc "${flags[@]}" "${sources[@]}" -o "$tool.new"
    mv "$tool.new" "$tool"
    printf '%s\n' "$stamp" >"$tool.stamp"
fi
if [ "${1:-}" = --build-only ]; then exit; fi
exec "$tool" "$@"
