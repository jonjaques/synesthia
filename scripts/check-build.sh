#!/usr/bin/env bash
#
# Look into a built Synesthia.app and say whether it is what its configuration
# is meant to be: the macOS and the processor it runs on, and that nothing of
# what only local builds have is in an app that ships.
#
#   ./scripts/check-build.sh <Synesthia.app> <Debug|Release|Direct>
#
# `make healthcheck` runs it on all three, and `build-appstore.sh` and
# `build-direct.sh` on what they are about to ship. It reads the app and changes
# nothing. Everything wrong is listed before it exits with 1.
set -euo pipefail

# What to look for, and whether a build has to have it (yes), mustn't (no), or
# may (any). To check something new, add a row. The kinds are
#
#   string       text in the app's own code
#   link         a framework or library the app's own code links
#   entitlement  a key it is signed with
#   plist        a key in its Info.plist
#
# A string has to be longer than 15 bytes, because Swift stores shorter ones in
# the instructions, and it has to be used by code that isn't thrown away. Whatever
# only local builds have gets a `yes` under Debug. That is why a Debug build is
# checked at all: a row that looks for the wrong thing would pass on the other two
# forever.
#
# `PLAYER_INTEGRATION is built in` is what PlayerIntegration.log() says. Without
# NSAudioCaptureUsageDescription macOS never asks for the permission, and system
# audio is silence. Xcode drops it from the build settings without a warning, so
# it comes from the two Info.plist files.
EXPECTATIONS='
# kind       | what                                 | Debug | Release | Direct
string       | PLAYER_INTEGRATION is built in       | yes   | no      | no
link         | Sparkle.framework                    | any   | no      | yes
entitlement  | com.apple.security.app-sandbox       | yes   | yes     | yes
plist        | NSAudioCaptureUsageDescription       | yes   | yes     | yes
'
FLOOR="27.0"
ARCHITECTURE="arm64"

usage() {
	echo "usage: $0 <Synesthia.app> <Debug|Release|Direct>" >&2
	exit 2
}
[[ $# -eq 2 ]] || usage
APP="${1%/}"
CONFIGURATION="$2"
case "$CONFIGURATION" in Debug | Release | Direct) ;; *) usage ;; esac

FAILURES=0
good() { printf '  ok    %s\n' "$1"; }
bad() {
	printf '  \033[1;31mFAIL  %s\033[0m\n' "$1"
	FAILURES=$((FAILURES + 1))
}

[[ -f "$APP/Contents/Info.plist" ]] || {
	echo "error: there is no app at $APP" >&2
	exit 2
}
printf 'Checking %s as %s\n' "$APP" "$CONFIGURATION"

# Everything is captured first and then matched against the variable. Piping into
# `grep -q` under `pipefail` turns a match into a failure of the pipeline, and a
# leak then reads as "nothing found" (see CLAUDE.md).
#
# In a Debug build the program itself is a stub, and the code is in
# Synesthia.debug.dylib next to it, so all of Contents/MacOS counts as the app's
# own code. The tests that `make test` leaves in Contents/PlugIns don't.
STRINGS=""
LINKS=""
for file in "$APP/Contents/MacOS/"*; do
	STRINGS+=$(strings -a "$file")$'\n'
	LINKS+=$(otool -L "$file")$'\n'

	name=$(basename "$file")
	archs=$(lipo -archs "$file")
	if [[ "$archs" == "$ARCHITECTURE" ]]; then
		good "$name is $archs"
	else
		bad "$name is built for \"$archs\", not for $ARCHITECTURE alone"
	fi
	floor=$(vtool -show-build "$file" | awk '$1 == "minos" { print $2 }' | sort -u)
	if [[ "$floor" == "$FLOOR" ]]; then
		good "$name needs macOS $floor"
	else
		bad "$name says it needs macOS \"$floor\", not $FLOOR"
	fi
done
ENTITLEMENTS=$(codesign -d --entitlements - --xml "$APP" 2>/dev/null || true)
PLIST=$(plutil -convert xml1 -o - "$APP/Contents/Info.plist")

minimum=$(plutil -extract LSMinimumSystemVersion raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)
if [[ "$minimum" == "$FLOOR" ]]; then
	good "Info.plist asks for macOS $minimum"
else
	bad "Info.plist asks for macOS \"$minimum\", not $FLOOR"
fi

# Building both targets in one configuration can leave a mix of the two that no
# further build repairs. In Debug the code links Sparkle and the Frameworks folder
# doesn't have it, so the app dies at launch. In Direct the code doesn't link it, and
# the app has no updater. Nothing in the source is to blame, so say what is (CLAUDE.md,
# "Two app targets").
MIXED="if both targets were built in $CONFIGURATION, this is a mix of the two: delete the app and build only one"
MISSING=""
while read -r library _; do
	[[ "$library" == @rpath/* ]] || continue
	library="${library#@rpath/}"
	[[ -e "$APP/Contents/MacOS/$library" || -e "$APP/Contents/Frameworks/$library" ]] ||
		MISSING+=" $library"
done <<<"$LINKS"
if [[ -z "$MISSING" ]]; then
	good "every library it brings along is there"
else
	bad "it links what isn't in the bundle and won't launch:$MISSING"
	echo "        $MIXED"
fi

while IFS='|' read -r kind what debug release direct; do
	# `read` on a single name trims the spaces around it.
	read -r kind <<<"$kind"
	read -r what <<<"$what"
	[[ -n "$kind" && "$kind" != \#* ]] || continue
	case "$CONFIGURATION" in
		Debug) read -r expected <<<"$debug" ;;
		Release) read -r expected <<<"$release" ;;
		Direct) read -r expected <<<"$direct" ;;
	esac

	case "$kind" in
		string) haystack="$STRINGS" needle="$what" ;;
		link) haystack="$LINKS" needle="/$what" ;;
		entitlement) haystack="$ENTITLEMENTS" needle="<key>$what</key>" ;;
		plist) haystack="$PLIST" needle="<key>$what</key>" ;;
		*) echo "error: a row of an unknown kind: $kind" >&2; exit 2 ;;
	esac
	found=no
	if grep -qF -- "$needle" <<<"$haystack"; then found=yes; fi

	case "$expected" in
		any) good "$kind \"$what\": $found, and either is fine" ;;
		"$found") good "$kind \"$what\": $found" ;;
		yes) bad "$kind \"$what\" is missing, and a $CONFIGURATION build has to have it" ;;
		no) bad "$kind \"$what\" is there, and a $CONFIGURATION build must not have it" ;;
		*) echo "error: a row that says neither yes, no nor any: $what" >&2; exit 2 ;;
	esac
	if [[ "$kind" == link && "$expected" != any && "$expected" != "$found" ]]; then
		echo "        $MIXED"
	fi
done <<<"$EXPECTATIONS"

if [[ $FAILURES -gt 0 ]]; then
	printf '%s is not a proper %s build\n' "$APP" "$CONFIGURATION" >&2
	exit 1
fi
