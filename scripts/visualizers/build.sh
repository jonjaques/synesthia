#!/bin/bash
#
# Compiles `make visualizers` into build/visualizers/tool, out of the app's own sources and
# without the app. Only what has changed is compiled again. `make healthcheck` runs this and
# not the tool, so that CI notices when it stops compiling.
#
# Everything in Synesthia/Visualizers, Song and Audio goes in, so a new visualizer needs no line here.
# What is left out needs the running app. If something new there does too, add it to `app_only`.
#
# Usage: scripts/visualizers/build.sh        (or: make build-visualizers)

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
app=$root/Synesthia
out=$root/build/visualizers/tool
work=$out/work
target=macos27.0

app_only=" MetalVisualizerView.swift CanvasPower.swift SongOverlay.swift "
# What SongClock names from elsewhere: a Player's Track, and whether this is a local build.
swift=("$app/Music/NowPlayingObserver.swift" "$app/PlayerIntegration.swift")
while IFS= read -r file; do
    case $app_only in
        *" $(basename "$file") "*) ;;
        *) swift+=("$file") ;;
    esac
done < <(find "$app/Visualizers" "$app/Song" "$app/Audio" -name '*.swift' | sort)
# `SongRehearsal`, which plays a whole song through the app's code. The tests use it too.
swift+=("$root/SynesthiaTests/SongPlay.swift" "$here"/*.swift)
metal=()
while IFS= read -r file; do metal+=("$file"); done < <(find "$app/Visualizers" -name '*.metal' | sort)

# As the project sets them, so that the app's files compile as they do there.
swift_flags="-O -swift-version 6 -default-isolation MainActor
    -enable-upcoming-feature InferIsolatedConformances
    -enable-upcoming-feature NonisolatedNonsendingByDefault
    -enable-upcoming-feature MemberImportVisibility
    -target arm64-apple-$target -module-name Visualizers"
metal_flags="-target air64-apple-$target"

# Another compiler or other flags, and nothing here is any good anymore. Neither is what is left
# of a file that is gone.
stamp=$(xcrun swiftc --version 2>&1; xcrun metal --version 2>&1; echo "$swift_flags $metal_flags"
    printf '%s\n' "${swift[@]}" "${metal[@]}")
if [ ! -f "$work/stamp" ] || [ "$stamp" != "$(cat "$work/stamp")" ]; then
    rm -rf "$work"
    mkdir -p "$work"
    printf '%s\n' "$stamp" >"$work/stamp"
fi

# ---- Swift. swiftc compiles only what a change concerns if it is told where to keep its notes.
{
    printf '{"": {"swift-dependencies": "%s/all.swiftdeps"}' "$work"
    for file in "${swift[@]}"; do
        part=$work/$(basename "$file" .swift)
        printf ',\n"%s": {"object": "%s.o", "swift-dependencies": "%s.swiftdeps",' "$file" "$part" "$part"
        printf ' "dependencies": "%s.d", "diagnostics": "%s.dia"}' "$part" "$part"
    done
    printf '}\n'
} >"$work/files.json"
# shellcheck disable=SC2086
swiftc $swift_flags -incremental -output-file-map "$work/files.json" -j "$(sysctl -n hw.ncpu)" \
    "${swift[@]}" -o "$work/visualizers" &
swift_job=$!

# ---- Shaders. A header counts for all of them. What each was compiled from is written down next
# to it, because dates don't say. A file that is put back can be older than what was made of the
# one in between, and an edit during a build is older than what the build then finishes.
headers=()
while IFS= read -r file; do headers+=("$file"); done < <(find "$app/Visualizers" -name '*.h' | sort)
jobs_running=()
compile() {
    local air=$work/$(basename "$1" .metal).air source
    source=$(md5 -r "$1" ${headers[@]+"${headers[@]}"})
    if [ -f "$air" ] && [ "$source" = "$(cat "$air.source" 2>/dev/null)" ]; then return; fi
    rm -f "$air.source"
    # shellcheck disable=SC2086
    { xcrun metal $metal_flags -c "$1" -o "$air.new" && mv "$air.new" "$air" \
        && printf '%s\n' "$source" >"$air.source"; } &
    jobs_running+=($!)
}
app_air=()
for file in "${metal[@]}"; do
    compile "$file"
    app_air+=("$work/$(basename "$file" .metal).air")
done
compile "$here/Strobe.metal"
failed=0
for job in "$swift_job" ${jobs_running[@]+"${jobs_running[@]}"}; do
    wait "$job" || failed=1
done
[ $failed = 0 ] || exit 1
xcrun metallib "${app_air[@]}" -o "$work/app.metallib"
xcrun metallib "$work/Strobe.air" -o "$work/controls.metallib"

# Moved into place, and only if it is another one, because a run may just be copying the last.
for file in visualizers app.metallib controls.metallib; do
    if ! cmp -s "$work/$file" "$out/$file"; then
        cp "$work/$file" "$out/$file.new"
        mv "$out/$file.new" "$out/$file"
    fi
done
