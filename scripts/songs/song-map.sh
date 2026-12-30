#!/bin/bash
#
# Makes the Song Map of a file as the app would, with Music Understanding answering, and prints
# what is in it.
#
# It compiles the app's own SongMapper. So this is what shows whether a song gets the right Drops
# and Sections, without opening it in the app and waiting for them.
#
# Usage: scripts/songs/song-map.sh [--build-only] [--analysis <folder>] [--map <folder>] <file>...
#                                                       (or: make song-map ARGS="<file>")
#
#   --analysis <folder>   writes <name>-analysis.json, what Music Understanding said. The tests
#                         have those of the test songs and make the maps of them.
#   --map <folder>        writes <name>.songmap, the map as the app stores it
#
# It takes about 15 seconds the first time, and half a minute more after an update of macOS, which
# prepares its models first.

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
app=$root/Synesthia
. "$here/compile.sh"

compile song-map SongMapTool \
    "$app/Song/BeatClock.swift" \
    "$app/Song/Levels.swift" \
    "$app/Song/DropEar.swift" \
    "$app/Song/FrameMoment.swift" \
    "$app/Song/Reading.swift" \
    "$app/Song/SongSound.swift" \
    "$app/Song/SongMap.swift" \
    "$app/Song/SongMapper.swift" \
    "$here/song-map.swift"
if [ "${1:-}" = --build-only ]; then exit; fi
exec "$tool" "$@"
