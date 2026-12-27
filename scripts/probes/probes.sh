#!/usr/bin/env bash
#
# The probes of plan 9: a small app that finds out what nobody knows yet about the
# Players, the tap, the ear and the beat of released songs. README.md next to this
# says in which order to go through them.
#
#   probes.sh            build the app and open it
#   probes.sh events     open the second copy, signed with automation.apple-events
#   probes.sh build      only build the two copies
#   probes.sh check      try everything that needs no person, no Player, no permission, and
#                        fail if the probes themselves are broken
#   probes.sh cost       what the seventeen sketches cost on this Mac (a few minutes)
#   probes.sh score [f]  how the clock did, from the results on the clipboard or in <f>
#
# Everything it makes goes into build/. What stays on the Mac besides is what somebody
# allowed, under a bundle ID of its own, and the app's container with its results. To be rid
# of the first:
#   tccutil reset All com.jonjaques.Synesthia.probes
# and of the second, move ~/Library/Containers/com.jonjaques.Synesthia.probes to the Trash in
# the Finder. A script that touches it can bring up a question.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
out=$root/build/probes

# Where score.py, steady.py and songs.py are. Package 2 of the plan moves them to
# scripts/songs, and then this line is the only one to change.
CLOCK=${CLOCK:-$root/docs/plans/09-synesthia-2/clock}
# The sketches, for `cost`. They go with the plan, and `cost` with them. By then `make
# visualizers` gives the GPU time of the real ones.
SKETCHES=${SKETCHES:-$root/docs/plans/09-synesthia-2/sketches}

ID=com.jonjaques.Synesthia.probes
NAME="Synesthia Probes"
SONGS="house drum-and-bass waltz"

say() { printf '\033[1m%s\033[0m\n' "$*"; }
fail() {
	printf '\033[1;31merror:\033[0m %s\n' "$*" >&2
	exit 1
}
python() { uv run --quiet --no-project --with numpy python "$@"; }

# Compares the access groups in the entitlements with the dictionaries of the
# installed Players. It reads the files and doesn't use `sdef`, which starts some apps
# to ask them.
check_groups() {
	local id app dictionary declared group
	for id in com.apple.Music com.spotify.client; do
		case $id in
			com.apple.Music) app=/System/Applications/Music.app ;;
			*) app=/Applications/Spotify.app ;;
		esac
		if [[ ! -d $app ]]; then
			echo "$app isn't installed, so its access groups in Probes.entitlements are unchecked"
			continue
		fi
		# Either can come out empty, and then the red line below says so.
		dictionary=$(cat "$app"/Contents/Resources/*.sdef 2>/dev/null || true)
		declared=$(grep -o '<access-group [^>]*' <<<"$dictionary" |
			sed -n 's/.*identifier="\([^"]*\)".*/\1/p' | sort -u || true)
		while read -r group; do
			if grep -qxF -- "$group" <<<"$declared"; then
				echo "$group is in the dictionary of $(basename "$app" .app)"
			else
				printf '\033[1;31m%s is not in the dictionary of %s\033[0m, which has: %s\n' \
					"$group" "$(basename "$app" .app)" "$(tr '\n' ' ' <<<"${declared:-no access groups}")"
			fi
		done < <(plutil -extract "com\.apple\.security\.scripting-targets.${id//./\\.}" json -o - \
			"$here/Probes.entitlements" | jq -r '.[]')
	done
}

# The songs that songs.py writes, for trying the clock without a Player.
make_songs() {
	local song
	[[ ! -f $out/songs/waltz.m4a ]] || return 0
	command -v uv >/dev/null || {
		echo "uv isn't installed, so the app comes without its test songs (brew install uv)"
		return 0
	}
	mkdir -p "$out/songs"
	python "$CLOCK/songs.py" "$out/songs"
	for song in $SONGS; do
		afconvert -f m4af -d aac -b 160000 "$out/songs/$song.wav" "$out/songs/$song.m4a"
	done
}

build() {
	local variant app identity entitlements
	mkdir -p "$out"
	make_songs
	swiftc -O -swift-version 6 -default-isolation MainActor -parse-as-library \
		-target arm64-apple-macos27.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
		"$here"/*.swift -o "$out/Probes"

	# For development, like the Debug build of Synesthia. A Mac without a certificate can
	# build it too, but macOS then forgets what was allowed with every new build.
	identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')
	[[ -n $identity ]] || echo "no Apple Development certificate, so it is signed ad hoc"
	for variant in targets events; do
		app="$out/$variant/$NAME.app"
		rm -rf "$app"
		mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
		cp "$out/Probes" "$app/Contents/MacOS/Probes"
		cp "$here/Info.plist" "$app/Contents/Info.plist"
		for song in $SONGS; do
			[[ ! -f $out/songs/$song.m4a ]] || cp "$out/songs/$song.m4a" "$app/Contents/Resources/"
		done
		[[ ! -f $out/cost.json ]] || cp "$out/cost.json" "$app/Contents/Resources/"
		entitlements="$out/$variant/Probes.entitlements"
		cp "$here/Probes.entitlements" "$entitlements"
		if [[ $variant == events ]]; then
			plutil -insert 'com\.apple\.security\.automation\.apple-events' -bool YES "$entitlements"
		fi
		codesign --force --options runtime --timestamp=none --identifier "$ID" \
			--entitlements "$entitlements" --sign "${identity:--}" "$app"
	done
	check_groups
}

# What a Player would send, for the app to hear. It has to come from outside, because a
# sandboxed app may not send it. The place is the time of day, which shows how late it is.
post() {
	osascript -l JavaScript -e 'function run([name]) {
		ObjC.import("Foundation");
		$.NSDistributedNotificationCenter.defaultCenter
			.postNotificationNameObjectUserInfoDeliverImmediately(name, $(), $({
				"Player State": "Playing", "Name": "nothing", "Duration": 215000,
				"Playback Position": $.NSDate.date.timeIntervalSince1970 }), true);
	}' "$ID.playerInfo"
}

# Whether macOS would ask on behalf of the copy that has just run. The app can't tell,
# because it gets the same -1744 either way. But tccd looks at the entitlements each time
# an app wants to know what it may do, and writes into the log what it misses.
would_ask() {
	local since=$1 notes
	notes=$(/usr/bin/log show --start "$since" --style compact --predicate "process == 'tccd' AND \
		eventMessage CONTAINS 'identifier=$ID,'" 2>/dev/null) || notes=""
	# tccd always writes something about an app that has just run.
	if [[ $notes != *"identifier=$ID,"* ]]; then
		echo "Apple Events: the log says nothing about this copy, so nobody knows whether macOS would ask"
	elif [[ $notes == *"kTCCServiceAppleEvents requires entitlement"* ]]; then
		echo "Apple Events: macOS won't even ask for this copy, because the hardened runtime wants automation.apple-events"
	else
		echo "Apple Events: macOS has nothing against asking for this copy"
	fi
}

# What has to be so on any Mac, or the probes can't be trusted. The rest of the report is what
# they found, and that can't be wrong. $1 is what this copy has to be signed with.
broken() {
	jq -r --arg variant "$1" --argjson songs "$2" '
		def seconds: ltrimstr("+") | rtrimstr(" s") | tonumber? // 0;
		(.findings.events[0].steps // []) as $steps
		| (if .isSandboxed and .variant == $variant then empty
			else "it has \(.variant), and should have \($variant)" end),
		(if ($steps | length) == 9 then empty else "only \($steps | length) of 9 Apple Events were sent" end),
		($steps[] | select(.code != 0) | "the made-up Player answered \(.name) with \(.code)"),
		($steps[] | select(.name | startswith("position ")) | select(.found | seconds < 19.9 or seconds > 25)
			| "after a jump of 20 s it is at \(.found) \(.name | ltrimstr("position "))"),
		(if (.late | length) > 0 then empty else "none of the made-up notifications arrived" end),
		(if .noticedJump then empty else "it missed the notification after a jump" end),
		(if .noticedSilence then empty else "it was wrong about a Player that says nothing after a jump" end),
		(if (.findings.clock | length) == $songs then empty
			else "it found the beat of \(.findings.clock | length) of \($songs) test songs" end)' "$3"
}

# Runs the app without a window, a sound or a question, first the one copy and then the
# other, and says what came out.
check() {
	local variant app posting report since signed songs problems all=""
	build
	songs=$(find "$out/songs" -name '*.m4a' 2>/dev/null | wc -l | tr -d ' ')
	for variant in targets events; do
		app="$out/$variant/$NAME.app"
		report="$out/check-$variant.json"
		: >"$report"
		since=$(date '+%Y-%m-%d %H:%M:%S')
		say "The copy in $variant"
		# Ends by itself when this script does, however that happens. Ctrl-C doesn't reach it.
		while kill -0 $$ 2>/dev/null && post; do sleep 1; done &
		posting=$!
		# Through `open`, or macOS would take whoever runs this script for the one who asks.
		open -n -g -j -W --stdout "$report" "$app" --args -check YES
		kill "$posting" 2>/dev/null || true
		wait "$posting" 2>/dev/null || true
		[[ -s $report ]] || fail "the app printed nothing"
		jq -r '
			def ms: . * 100 | round / 100 | "\(.) ms";
			"sandboxed: \(.isSandboxed), \(.variant)",
			(.permissions | to_entries[] | "macOS about \(.key): \(.value)"),
			"Core Audio lists \(.audioProcesses) processes, of the Players: \(.playersInCoreAudio)",
			(.findings.outputs[] | "output, \(.transport)\(if .isDefault then " (in use)" else "" end): " +
				"\((.deviceLatency + .streamLatency) / .rate * 1000 | ms) to the ear, " +
				"\((.deviceLatency + .streamLatency + .safetyOffset + .bufferSize) / .rate * 1000 | ms) in all"),
			"from drawing to the glass: \(if .glass then .glass | ms
				else "unknown, because no frame got there. Is the display off?" end)",
			"made-up notifications: \(.late | length), \(.late | sort | .[length / 2 | floor] // 0 | ms) late",
			"after a jump: \(if .noticedJump then "noticed the notification" else "MISSED the notification" end), " +
				"\(if .noticedSilence then "and that there was none" else "and NOT that there was none" end)",
			(.findings.events[] | "\(.player), before \(.before), after \(.after)",
				(.steps[] | "  \(.name): \(if .code == 0 then .found else .code end)"))' "$report"
		would_ask "$since"
		signed="scripting-targets alone"
		[[ $variant == targets ]] || signed="scripting-targets and apple-events"
		problems=$(broken "$signed" "$songs" "$report")
		[[ -z $problems ]] || all+=$'\n'"  in $variant: ${problems//$'\n'/$'\n'  in $variant: }"
	done
	if [[ -f $out/songs/house-truth.json ]]; then
		say "The clock on the test songs, and the beats against steady.py and the truth"
		jq .findings "$out/check-targets.json" >"$out/check-findings.json"
		python "$here/score_songs.py" "$CLOCK" "$out/check-findings.json" --test-songs "$out/songs" ||
			all+=$'\n'"  the clock: see above"
	fi
	[[ -z $all ]] || fail "the probes are broken.$all"
	say "The probes work"
}

score() {
	local results=${1:-$out/results.json}
	if [[ $# -eq 0 ]]; then
		mkdir -p "$out"
		pbpaste >"$results"
		jq -e .clock "$results" >/dev/null 2>&1 ||
			fail "the clipboard has no results. Press \"Copy Results\" in the app first."
		echo "The results are in $results"
	fi
	python "$here/score_songs.py" "$CLOCK" "$results"
}

cost() {
	[[ -d $SKETCHES ]] || fail "the sketches are gone. Use \`make visualizers\`, which measures the real ones."
	"$SKETCHES/build.sh"
	python "$here/cost.py" "$root/build/sketches" "$out/cost.json"
}

case ${1:-open} in
	# Not `build && open`. Bash goes on after errors in a function in front of `&&`, and would
	# open what the last build left.
	open)
		build
		open -n "$out/targets/$NAME.app"
		;;
	events)
		build
		open -n "$out/events/$NAME.app"
		;;
	build) build ;;
	check) check ;;
	cost) mkdir -p "$out" && cost ;;
	score) shift && score "$@" ;;
	*) sed -n '3,14p' "$0" | cut -c3- && exit 2 ;;
esac
