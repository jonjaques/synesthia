# compile <tool> <module> <source>...
#
# Makes a command line tool in build/songs out of the app's own sources, and leaves its path in
# $tool. It does so again when one of the sources, the compiler or its flags have changed.
#
# This isn't run but read, by the scripts next to it that have set $root.

compile() {
    local module=$2 stamp
    tool=$root/build/songs/$1
    shift 2
    # As the project sets them, so that the app's files compile as they do there.
    local flags=(
        -O -wmo -parse-as-library -swift-version 6 -default-isolation MainActor
        -enable-upcoming-feature InferIsolatedConformances
        -enable-upcoming-feature NonisolatedNonsendingByDefault
        -enable-upcoming-feature MemberImportVisibility
        -target arm64-apple-macos27.0 -module-name "$module"
    )
    # What the tool was made of. Not by date: a file that is put back can be older than what was made
    # of the one in between, and another Xcode doesn't touch any of them.
    stamp=$(xcrun swiftc --version 2>&1; echo "${flags[*]}"; md5 -r "$@")
    if [ ! -x "$tool" ] || [ "$stamp" != "$(cat "$tool.stamp" 2>/dev/null)" ]; then
        mkdir -p "$root/build/songs"
        rm -f "$tool.stamp"
        xcrun swiftc "${flags[@]}" "$@" -o "$tool.new"
        mv "$tool.new" "$tool"
        printf '%s\n' "$stamp" >"$tool.stamp"
    fi
}
