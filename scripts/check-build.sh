#!/usr/bin/env bash
#
# Look into a built Synesthia.app and say whether it is what its configuration
# is meant to be: the macOS and the processor it runs on, the Players it may
# control, and that nothing of what only local builds have is in an app that ships.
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
#   symbol       a function of the system that the app's own code calls
#   entitlement  a key it is signed with
#   plist        a key in its Info.plist
#
# A string has to be longer than 15 bytes, because Swift stores shorter ones in
# the instructions, and it has to be used by code that isn't thrown away. Whatever
# only local builds have gets a `yes` under Debug. That is why a Debug build is
# checked at all: a row that looks for the wrong thing would pass on the other two
# forever.
#
# `PLAYER_INTEGRATION is built in` is what PlayerIntegration.log() says, and `not
# listened to` is from the panel that shows what the Beat Clock knows. Without
# NSAudioCaptureUsageDescription macOS never asks for the permission, and system
# audio is silence. Xcode drops it from the build settings without a warning, so
# it comes from the two Info.plist files.
#
# AESendMessage is how PlayerRemote sends every Apple Event, whichever Player it is
# for, so it stands for all of MUSIC_APP_SOURCE. "Covers come from i.scdn.co" is the
# note under "Connect Spotify", which can't be there without the code that loads them.
# "Ask Shazam for Names" is the switch in Settings. "Remembered Songs" is the folder that
# song memory keeps its files in, and SongMemory the type it is about, whose name is in the
# app for as long as the type is. One `import ShazamKit` outside the
# condition is enough to link the framework, and `otool -L` lists weak and delayed links as
# well as the ordinary ones.
# Which Players the entitlements name is compared further down.
EXPECTATIONS='
# kind       | what                                 | Debug | Release | Direct
string       | PLAYER_INTEGRATION is built in       | yes   | no      | no
string       | Covers come from i.scdn.co           | yes   | no      | no
string       | not listened to, goes by the Hits    | yes   | no      | no
string       | Ask Shazam for Names                 | yes   | no      | no
string       | Remembered Songs                     | yes   | no      | no
string       | SongMemory                           | yes   | no      | no
link         | ShazamKit.framework                  | yes   | no      | no
link         | Sparkle.framework                    | any   | no      | yes
symbol       | AESendMessage                        | yes   | no      | yes
link         | MusicUnderstanding.framework         | yes   | yes     | yes
entitlement  | com.apple.security.app-sandbox       | yes   | yes     | yes
entitlement  | com.apple.security.automation.apple-events | yes | no  | yes
plist        | NSAppleEventsUsageDescription        | yes   | no      | yes
plist        | NSAudioCaptureUsageDescription       | yes   | yes     | yes
'
FLOOR="27.0"
ARCHITECTURE="arm64"

# The Players a build may control are the ones with `isScriptable: true` in this table,
# and there is no second list of them here.
PLAYER_TABLE="$(dirname "$0")/../Synesthia/Music/NowPlayingObserver.swift"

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
SYMBOLS=""
for file in "$APP/Contents/MacOS/"*; do
	STRINGS+=$(strings -a "$file")$'\n'
	LINKS+=$(otool -L "$file")$'\n'
	# It says "no symbols" about the stub for previews in a Debug build, which is fine.
	SYMBOLS+=$(nm -u "$file" 2>/dev/null)$'\n'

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
		symbol) haystack="$SYMBOLS" needle="_$what" ;;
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

# What an app that ships says about the sound has to be all there is to say. A local build
# remembers songs, and says so in the same place.
KEPT="It is never saved or sent anywhere."
sentence=$(plutil -extract NSAudioCaptureUsageDescription raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)
case "$CONFIGURATION" in
	Debug) pattern="*$KEPT*fingerprint*" ;;
	*) pattern="*$KEPT" ;;
esac
# shellcheck disable=SC2254
case "$sentence" in
	$pattern) good "the dialog about system audio says what is kept" ;;
	*) bad "the dialog about system audio doesn't say what a $CONFIGURATION build keeps: \"$sentence\"" ;;
esac

# The microphone's sound is listened to for the beat in every build, so the dialog says how much of it
# there is at any time. macOS asks once per Mac.
sentence=$(plutil -extract NSMicrophoneUsageDescription raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)
case "$sentence" in
	*"last 16 seconds"*"never saved or sent anywhere.") good "the dialog about the microphone says what is kept" ;;
	*) bad "the dialog about the microphone doesn't say what is kept: \"$sentence\"" ;;
esac

# What the app reads out of its own bundle. The tests run in one of the two targets only, so
# nothing else would notice that a file is missing from the other: the button that plays the
# Demo Track would do nothing on a new Mac, and the gallery would be empty tiles.
VISUALIZERS=$("$(dirname "$0")/take-screenshots.sh" --list)
if [[ -z "$VISUALIZERS" ]]; then
	echo "error: take-screenshots.sh --list names no visualizers" >&2
	exit 2
fi
MISSING=""
RESOURCES=0
for file in DemoLoop.m4a DemoLoop.songmap PrivacyInfo.xcprivacy $(sed 's/$/.jpg/' <<<"$VISUALIZERS"); do
	RESOURCES=$((RESOURCES + 1))
	[[ -s "$APP/Contents/Resources/$file" ]] || MISSING+=" $file"
done
if [[ -z "$MISSING" ]]; then
	good "the Demo Track, the privacy manifest and a picture of every visualizer: $RESOURCES files"
else
	bad "missing from Contents/Resources, or empty:$MISSING"
fi

# Apple Events need the same Players named in three more places, which nothing in the
# build compares: the way macOS lets this build reach them, and the sentence in its
# dialog. A Player missing from an entitlement refuses every command with an error that
# reads as if the user had said no.
#
# Every `MediaPlayer(…)` with `isScriptable: true`, as "<bundle ID> <name>".
SCRIPTABLE=$(awk '
	/MediaPlayer\($/ { row = ""; inside = 1; next }
	inside { row = row $0 }
	inside && /\)$/ {
		inside = 0
		if (row !~ /isScriptable: true/) next
		id = row; sub(/.*bundleID: "/, "", id); sub(/".*/, "", id)
		name = row; sub(/.*[^A-Za-z]name: "/, "", name); sub(/".*/, "", name)
		print id, name
	}' "$PLAYER_TABLE" | sort)
# Written some other way, a Player would be missing from the list, and an app that can't
# control it would pass.
if [[ -z "$SCRIPTABLE" || $(wc -l <<<"$SCRIPTABLE") -ne $(grep -c 'isScriptable: true' "$PLAYER_TABLE") ]]; then
	echo "error: can't read the Players out of $PLAYER_TABLE, got \"$SCRIPTABLE\"" >&2
	exit 2
fi
SCRIPTABLE_IDS=$(awk '{ print $1 }' <<<"$SCRIPTABLE")

# Debug asks for the access groups that the Players declare, and Direct has the exception
# (docs/macos-integration.md, "Entitlements").
case "$CONFIGURATION" in
	Debug) targets="$SCRIPTABLE_IDS" exception="" ;;
	Release) targets="" exception="" ;;
	Direct) targets="" exception="$SCRIPTABLE_IDS" ;;
esac

# An entitlement as sorted lines: the keys of a dictionary, or the strings of an array.
entitlement() {
	local key="${1//./\\.}" value
	value=$(plutil -extract "$key" xml1 -o - - <<<"$ENTITLEMENTS" 2>/dev/null) || return 0
	if grep -q '<dict>' <<<"$value"; then
		value=$(plutil -extract "$key" raw -o - - <<<"$ENTITLEMENTS")
	else
		value=$(sed -n 's/.*<string>\(.*\)<\/string>.*/\1/p' <<<"$value")
	fi
	sort <<<"$value"
}

compare_players() {
	local what="$1" expected="$2" found
	found=$(entitlement "$what")
	# On one line each, for the report.
	found="${found//$'\n'/, }"
	expected="${expected//$'\n'/, }"
	if [[ "$found" == "$expected" ]]; then
		good "$what: ${found:-nobody}"
	else
		bad "$what is for ${found:-nobody}, and in a $CONFIGURATION build it has to be for ${expected:-nobody}"
	fi
}
compare_players com.apple.security.scripting-targets "$targets"
compare_players com.apple.security.temporary-exception.apple-events "$exception"

if [[ "$CONFIGURATION" != Release ]]; then
	sentence=$(plutil -extract NSAppleEventsUsageDescription raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)
	while read -r _ name; do
		if grep -qF -- "$name" <<<"$sentence"; then
			good "the dialog about Apple Events names $name"
		else
			bad "the dialog about Apple Events doesn't name $name: \"$sentence\""
		fi
	done <<<"$SCRIPTABLE"
fi

if [[ $FAILURES -gt 0 ]]; then
	printf '%s is not a proper %s build\n' "$APP" "$CONFIGURATION" >&2
	exit 1
fi
