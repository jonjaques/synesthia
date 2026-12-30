#!/bin/bash
#
# Has the app's own Beat Clock listen to the three test songs, with Music Understanding
# answering, and prints how well it did. The tests do the same with stored Readings. So this is
# what notices when an update of macOS hears the songs differently.
#
# It compiles the clock out of the app's sources and without the app. score.py would need uv, and
# would judge the Python that the app's clock was made from. This one judges what people get.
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
. "$here/compile.sh"

compile score-clock ScoreClock \
    "$app/Audio/AudioAnalyzer.swift" \
    "$app/Song/BeatClock.swift" \
    "$app/Song/BeatCount.swift" \
    "$app/Song/BeatGrid.swift" \
    "$app/Song/DropEar.swift" \
    "$app/Song/FirstPlay.swift" \
    "$app/Song/FrameMoment.swift" \
    "$app/Song/HitCount.swift" \
    "$app/Song/KnownSong.swift" \
    "$app/Song/Levels.swift" \
    "$app/Song/Reading.swift" \
    "$app/Song/SongFollower.swift" \
    "$app/Song/SongListener.swift" \
    "$app/Song/SongMap.swift" \
    "$app/Song/SongMoment.swift" \
    "$app/Song/SongSound.swift" \
    "$root/SynesthiaTests/SongJudge.swift" \
    "$root/SynesthiaTests/SongPlay.swift" \
    "$here/score-clock.swift"
if [ "${1:-}" = --build-only ]; then exit; fi
exec "$tool" "$@"
