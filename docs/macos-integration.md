# macOS integration

Everything platform-specific: permissions, sandboxing, reading and driving
other apps' music playback, window chrome, and the Xcode project's non-obvious
configuration. If a feature "works but silently does nothing", the answer is
usually on this page.

## Permissions (TCC)

macOS gates access to sensitive capabilities behind **TCC** ("Transparency,
Consent, and Control") — the system that shows "_App X would like to…_"
prompts and remembers the answer in System Settings › Privacy & Security.
Denials usually surface as _errors or empty results, not crashes_, which is
why the app watches for specific error codes and shows hint banners.

Synesthia touches three TCC domains:

| Permission                  | Triggered by                                    | Needed for          | On denial                                          |
| --------------------------- | ----------------------------------------------- | ------------------- | -------------------------------------------------- |
| System Audio Recording      | `AudioDeviceCreateIOProcID` on the tap's device | System audio source | **nothing**: only zeros arrive → permission card   |
| Microphone                  | `AVCaptureDevice.requestAccess`                 | Audio input source  | `microphoneDenied` error → permission card         |
| Automation → Music, Spotify | a click on "Connect …", for each by itself      | buttons and covers  | error -1743 → banner, and the badge stops offering |

Note what is **not** in that table: knowing what is playing. That needs no
permission at all — see [Now playing](#now-playing-three-layers) below. The
Automation row is the only optional one, is never triggered without a click that
asks for it, and does not exist in the Mac App Store build.

System audio is in the pane _Screen & System Audio Recording_, which has two lists. The
app is in the lower one, _System Audio Recording Only_. macOS has no call that says
whether it is turned on there, and [the audio pipeline](audio-pipeline.md#system-audio--systemaudiotap)
explains how the app finds out. Somebody who only ever allowed screen recording, for a
version before 1.4 or on an older macOS, is asked once more.

## Sandbox and entitlements

The app is **sandboxed** (`ENABLE_APP_SANDBOX`), so every capability outside
the container must be declared in `Synesthia.entitlements` (repo root,
deliberately _outside_ the `Synesthia/` source folder so Xcode's synced
group doesn't treat it as a resource):

- `com.apple.security.device.audio-input` — microphone/line-in
- `com.apple.security.files.user-selected.read-only` — files chosen in the open panel
- `com.apple.security.files.bookmarks.app-scope` — so a chosen file survives relaunch

`com.apple.security.network.client` is for Sparkle in the Direct build. Local builds have it for
Spotify's covers and for [Shazam](#asking-shazam-songnames) as well. The App Store build doesn't
have it.

Controlling Music and Spotify takes two more. The first is
`com.apple.security.automation.apple-events`, for sending Apple Events at all. The
second says to whom, and there are two ways to say it:

| Build                                       | Entitlement                            | What it allows                                                                                                          |
| ------------------------------------------- | -------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| Direct (`Synesthia-Direct.entitlements`)    | `…temporary-exception.apple-events`    | every event, to the bundle IDs in the list                                                                              |
| local ones (`Synesthia-Debug.entitlements`) | `com.apple.security.scripting-targets` | the access groups named for each: `com.apple.Music.playback` and `.library.read`, `com.spotify.playback` and `.library` |
| App Store (`Synesthia.entitlements`)        | neither                                | nothing                                                                                                                 |

Both Players do declare access groups in their scripting dictionaries (`sdef
/System/Applications/Music.app` shows Music's), so the exception isn't needed for lack
of them. It is there because it is what 1.4 shipped with. Local builds try out the
groups, which allow less and are what Apple means to be used. With groups a Player can
turn down an event by itself, with the same -1743 that means the user said no.
`PlayerRemote.connect` tells the two apart by what macOS says about the permission.
Groups don't replace `automation.apple-events`. With the hardened runtime macOS wants
both, or it refuses without asking.

Which Players are in those lists is decided in one place, `isScriptable` in the
`MediaPlayer` table. `scripts/check-build.sh` reads the table and compares it with the
entitlements of the built app, and with the sentence in macOS's dialog.

Sandbox violations are the classic cause of _silent_ failures (e.g. reading
a file outside the container just fails); check here before debugging logic.

## Now playing: three layers

"What is playing, and can we control it?" is not one feature but three, each
with its own permission cost. They are deliberately independent, so losing the
top layer costs nothing below it.

| Layer                 | Mechanism                                 | Permission           | Builds      |
| --------------------- | ----------------------------------------- | -------------------- | ----------- |
| 1. Hearing the audio  | Core Audio tap                            | System audio (above) | both        |
| 2. Knowing the track  | distributed notifications from the player | **none**             | both        |
| 3. Driving the player | Apple Events                              | Automation, opt-in   | Direct only |

There is deliberately **no separate "Music app" audio source**. There never
really was one: Music exposes no audio stream, so that source was already
listening through the same capture as System Audio — the only
difference was the metadata, which is now layer 2 and applies to every player.
Making it a source meant a user had to know which of two identical-sounding
options to pick. Stored settings naming `musicApp` migrate to `systemAudio`
(`AppState.migrated`). What does make a difference is whether system audio hears
[everything or only Music and Spotify](audio-pipeline.md#everything-or-only-music-and-spotify),
and that is a choice within the source.

### Layer 2: knowing the track, for free (`NowPlayingObserver`)

Media players broadcast their own state as **distributed notifications** — the
system-wide `NSNotification` bus, delivered by `distnoted`. The payload carries
title, artist, album and play state:

| Player  | Notification                                                         | Verified                    |
| ------- | -------------------------------------------------------------------- | --------------------------- |
| Music   | `com.apple.Music.playerInfo` (+ `com.apple.iTunes.playerInfo` alias) | macOS 26.5                  |
| Spotify | `com.spotify.client.PlaybackStateChanged`                            | Spotify desktop, macOS 26.5 |

This asks for **nothing**: no entitlement, no TCC prompt, no private API, no
polling. It is the reason the Mac App Store build can show a now-playing badge
at all, and it replaced a 1 Hz Apple Events poll that needed an entitlement the
store build could not have.

Five things worth knowing before touching it:

- **The sandbox does not strip `userInfo`.** This is widely claimed and is
  wrong. The documented restriction is on sandboxed _senders_ — a sandboxed app
  may not _post_ a `userInfo` dictionary. Receiving one is fine, verified on
  macOS 26.5 by running an ad-hoc-signed sandboxed binary (container created,
  so the sandbox was live) and watching full payloads arrive. If you are ever
  tempted to "fix" this by adding an entitlement, don't; there isn't one.
- **`suspensionBehavior: .deliverImmediately` is mandatory, not a tweak.** The
  default coalesces notifications while the app is inactive, and inactive is the
  _normal_ case here: the user is in Spotify picking the next song while
  Synesthia renders behind it. Immediate delivery is also the reason the code
  uses the selector-based `addObserver` — the block-based overload has no
  suspension argument, which is what `NotificationRelay` exists to bridge.
- **Key spellings are a dialect problem.** Music and Spotify agree on `Name`,
  `Artist`, `Album` and `Player State` but not on track identity
  (`PersistentID`, an `NSNumber`, vs `Track ID`, a `spotify:track:…` string).
  Each field takes the first key present rather than using a per-player map, so
  a new player row usually needs no parsing changes — and a dialect that isn't
  recognized yields no title, which is dropped, so a wrong guess is inert
  rather than visible.
- **A broadcast only fires on a transition.** Launching into already-playing
  music therefore shows no badge until the next track or play/pause. Layer 3
  closes that for connected Players with `PlayerRemote.askConnectedPlayers`; the
  store build simply picks the badge up a song late, and nothing else in its UI
  depends on it. In a local build [Shazam](#asking-shazam-songnames) does: a Player
  that hasn't said anything can't keep it from being asked.

- **There is more in them than the badge needs.** The length of the track is in Music's
  `Total Time` and in Spotify's `Duration`, both said to be in milliseconds, and Spotify adds
  `Playback Position` in seconds. In a local build `PlayerReport` reads them for
  [song memory](audio-pipeline.md#part-5-songs-that-have-played-before), which can't do without the
  length. **The table above doesn't vouch for them.** We have seen Music's in one notification on
  macOS 26.5: 292,504 for a song of 4:52. What Spotify sends we only know from other people's notes,
  and none of it is documented. So a number that makes no sense counts as not said, and if song memory
  never counts a song, `PlayerReport` is the first place to look. When somebody goes to another place
  in a track, neither Player is known to say anything.

`.stopped` is kept distinct from a paused track: players post it when playback
ends altogether, and it means the badge should _go away_ rather than freeze on
the last song. Two players running at once is a real case (Music paused,
Spotify playing), so reports are ranked and whoever is actually playing wins
regardless of who reported last.

### Layer 3: driving the player (`PlayerRemote`)

Apple Events, macOS's decades-old inter-app scripting mechanism. This is the only way
to get at the buttons, the position in the song and the cover, and it is the only part
that costs a permission. What ships uses the buttons and Music's cover, and nothing in it
asks for the position by itself. It has five files in `Synesthia/Music/`:

| File                      | What it knows                                                                                                                                                               |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `PlayerDialect.swift`     | the four-character codes of each Player's commands and properties, and how to read its answers. Pure values                                                                 |
| `PlayerChannel.swift`     | how to send an event and wait for the answer: on queues of the Player's own, never the main thread, with a limit. `PlayerLine` is the seam where tests put a made-up Player |
| `PlayerRemote.swift`      | who is connected, what the buttons do, the position, the cover                                                                                                              |
| `PlayerRemoteError.swift` | what an error number means for the connection, and what the user reads                                                                                                      |
| `SpotifyCovers.swift`     | loads a cover from Spotify's server. Only in builds with `PLAYER_INTEGRATION`                                                                                               |

```mermaid
sequenceDiagram
    actor U as User
    participant App as Synesthia
    participant Q as The Player's queue
    participant TCC as macOS (TCC)
    participant P as Music / Spotify

    Note over App: badge is already showing, layer 2 needed no permission
    U->>App: "Connect Spotify" (badge, source menu, Playback menu or Settings)
    App->>Q: may we? (the only call that may bring up a dialog)
    Q->>TCC: AEDeterminePermissionToAutomateTarget
    TCC-->>U: permission prompt
    U->>TCC: Allow
    Q->>P: get player state, name, artist, album, ID
    P-->>App: what is playing
    App->>P: get the cover (3 tries at most, it can lag behind the song)
    Note over App: transport buttons appear next to the song
```

Codes and no AppleScript, for three reasons. `NSAppleScript` runs on the main thread
only, so one Player that hangs stops the picture. Its timeouts are whole seconds inside
the script. And it compiles against the Player's dictionary, which it has to load
first. The codes come from those dictionaries (`sdef` prints Music's). To support
another Player, add a row to `MediaPlayer` and one to `PlayerDialect`. Read its codes in the `.sdef`
file in its `Contents/Resources`, because `sdef` starts an app that makes up its dictionary at run time. A test builds
every command for every scriptable Player and fails if one is missing.

**Permission.** The question always arrives one click after somebody asked for exactly
that, never at launch. Every other event is sent with `kAEDoNotPromptForUserConsent`, so
it fails with -1744 instead of asking. Each Player is connected by itself, and the
answer is remembered under `playerControl.<id>`: true, false, or missing as long as
nobody has answered. After a no the badge stops offering. The menus and _Settings ▸
Music and Spotify_ still do, and that is also where a Player is disconnected. 1.4 had one
switch for both (`playerControlEnabled`). If it was on, each Player that macOS already
allows is connected without a question the first time it is seen running.

**Waiting.** A command gets 3 seconds, a question 2 and a cover 8. After that the app
goes on, and says so if it was a button. An event that has spent half of that in the
queue isn't sent any more, or a Player that wakes up would skip through every click that
was made while it hung. Covers have a queue of their own next to the one for everything
else. Music may have to load the cover of a streamed song first, and "Next" must not wait in
line behind that. When the song changes, the cover of the one before is no longer asked for.

**Position.** `followPosition()` keeps `position` up to date for as long as the task that
calls it runs, and the Player is asked once a second only while there is one. Each time
that is two events, one for the state and one for the position. In a local build
[song memory](audio-pipeline.md#part-5-songs-that-have-played-before) needs it, with "Remember
Songs" turned on, for as long as it listens. [The timeline](#the-timeline) asks for nothing of its
own, because only a song that is remembered has one. A connected Player that is in the badge then gets
two events a second for hours. Between two reads, `PlayerPosition.seconds(at:)` works out where
the song is, on the clock of `CACurrentMediaTime()`. `jump(to:)` sets it as soon as the
Player has answered, and doesn't wait for the next read. To compare it
with the Player, start the app with `-logPosition YES` and watch the log:

```bash
open "$(make -s app-path)" --args -logPosition YES
log stream --level debug --predicate 'category == "player-control"'
```

**Covers.** Music hands over the picture: `raw data` of the first artwork is the original
JPEG or PNG, and `data` is what it converts to when there is none. It can come later than
the song does, hence the tries, and it is filed under the track's `artworkKey` so that a
slow one can't land on the next song. Spotify only has a link. What ships doesn't follow
it, and shows the palette tile instead. With `PLAYER_INTEGRATION`, `SpotifyCovers` loads
it, over HTTPS and from `i.scdn.co` alone, without cookies or a cache, and only after a
click on "Connect Spotify", where the button says so. Somebody who comes from 1.4 already
connected hasn't seen that, so they get no covers until they turn Spotify off and on again,
and the row in Settings says so.

What the errors mean (`PlayerRemoteError`):

| Code       | Meaning                                                                 | What the app does                        |
| ---------- | ----------------------------------------------------------------------- | ---------------------------------------- |
| -1743      | the user said no, now or in System Settings                             | disconnects, and says where to change it |
| -1744      | macOS would have to ask                                                 | offers to connect again                  |
| -600, -609 | the Player isn't running, or quit just now                              | stays connected                          |
| -1712      | no answer in time                                                       | stays connected                          |
| -1711      | the app itself lost interest, for example because the song has changed  | nothing                                  |
| -1728      | there is no such thing, for example a current track while nothing is on | carries on without it                    |

A -600 while the Player is plainly running can mean that the app isn't signed for it. Then its bundle ID or its access
groups are missing in the [entitlements](#sandbox-and-entitlements) of that build.

### The artwork tile

With no cover art — for every Player in the store build, and for Spotify in everything
that ships — the badge does not draw an empty square. `ArtworkTile` fills it with a gradient sampled
from the _current visualizer's palette_, at an offset hashed from the album
name, with the player's Dock icon in the corner
(`NSRunningApplication.icon`, which needs no file access and so works in the
sandbox, unlike `NSWorkspace.icon(forFile:)` against `/Applications`).

The hash is hand-rolled FNV-1a rather than `String.hashValue`, because Swift
seeds its hasher per process: `hashValue` would give the same album a different
colour on every launch, and stability is the one property the tile most needs.
Seeding on the album rather than the track means playing straight through a
record doesn't strobe through hues.

### Asking Shazam (`SongNames`)

Only in builds with `PLAYER_INTEGRATION`. A browser, a radio and a turntable don't say what
they play. For those the app can ask Shazam, once somebody has turned on _Settings ▸ Other
Music ▸ Ask Shazam for Names_. The switch is off at first, and nothing is asked while it is.

```mermaid
flowchart LR
    SL["SongListener<br>the last 16 s"] -- "how long, how quiet,<br>which song" --> NS["NameSearch<br>ask now?"]
    NP["NowPlayingObserver<br>is a Player playing?"] --> NS
    NS -- "a Question" --> SC["ShazamCatalog<br>the last 12 s → signature"]
    SC -- "about 2 KB" --> APPLE(["Shazam's catalog, at Apple"])
    APPLE -- "title, artist, link" --> NS
    NS -- "if it is still the same song" --> AS["AppState.nowPlaying"]
```

| File                  | What it knows                                                                                                                                                                                                                                      |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SongNames.swift`     | `NameSearch`, a pure value that says when to ask and what becomes of an answer. `SongNames`, which does it. The switch in Settings                                                                                                                 |
| `ShazamCatalog.swift` | how to make a signature and ask with it. Apart from song memory's `SongFinder.swift`, which has a catalog of its own, the only file that imports ShazamKit. `SongCatalog` is the seam where tests put a made-up one, so no test ever asks Shazam's |

**When it asks.** The Source is an audio input, or system audio that hears everything. No
Player says that it is playing. The canvas can be seen. And there have been twelve seconds
of sound without a break since all of that became true, because twelve are what Shazam takes.
So what was heard before the switch was turned on never goes out, and neither does the end
of what Spotify has just played.

- With an answer, it asks again after three minutes. The next song can follow without a silence.
- Without one, it asks twice more, 30 seconds apart. It makes no difference whether Shazam
  doesn't know the song, can't be reached or never answers.
- After three in vain it waits for the next song. On the radio that can come without the ten
  seconds of silence that end a song. So if Shazam has said all three times that it doesn't
  know this one, it gets one more question whenever the Beat Clock finds another beat. That one
  goes out twelve seconds later, and never less than three minutes after the last. An error or
  no answer isn't worth another question.
- When no canvas could be seen for three minutes, everything starts over, because by then it can
  be any song. With system audio that comes by itself, since the tap rests too.

**What it can't know.** A Player only speaks up when something changes. Whoever opens the app in
the middle of a song from Spotify has a Player that plays and hasn't said so. If it isn't
connected, system audio hears everything and the switch is on, a fingerprint of that song goes to
Apple, until Spotify pauses or goes on to the next. Connected Players are asked at launch, and
"Only Music and Spotify" asks nothing at all.

**What becomes of an answer.** `AppState.nowPlaying` shows it with a link to Apple Music. A
Player that begins to play wins at once. The name goes when the song ends, as `SongListener`
counts them, with the Source, with the switch, and after three times in a row in which Shazam
didn't know what it heard. An answer that comes after any of these is for nobody and is thrown
away. So is one that comes after the answer to a later question, because the songs may have
changed in between without a silence. Every question has a number for that.

**What is kept.** Nothing. The name is in memory and in the badge. It isn't in the title of
the window either, as a Player's Track is, because macOS may write that down to restore the
window. The log has no names in it, and a test looks for one in the settings, the log and
the app's container. What goes to Apple is the signature, which can't be turned back into
sound. While the switch is on, the welcome sheet says so.

**Errors** put up nothing. The badge stays as it is, a line in Settings says that Shazam didn't
answer, and the log gets the numbers once:

```bash
log stream --predicate 'category == "song-names"'
```

ShazamKit says 202 for a missing network and probably for a missing permission too, with the
reason in the error underneath. NSURLErrorDomain in there is the network.

**Apple has to allow it for the App ID.** Shazam's catalog only answers apps whose App ID has
ShazamKit ticked. For local builds that is `com.jonjaques.Synesthia.debug`. On
[developer.apple.com](https://developer.apple.com/account/resources/identifiers/list), under
_Certificates, Identifiers & Profiles ▸ Identifiers_, choose the App ID, or add it with **+** if
it isn't there. Tick _ShazamKit_ on the tab _App Services_, and save. There is no entitlement for
it, so nothing in the project changes.

**Before other people get it**, there is more to do than for a local build:

- The Apple Developer Program License Agreement (section 3.3.6 E, as of December 2026) says that an
  app which shows a song ShazamKit found has to link to it, if Apple Music has it, the way the
  [Apple Music Identity Guidelines](https://marketing.services.apple/apple-music-identity-guidelines)
  ask for. The badge links there, but it is a plain button. Whether they want their own "Listen on
  Apple Music" badge next to it has to be settled then. Shazam's logo isn't required.
- The same section forbids using the answers to build or improve another service that recognizes
  music, and to check who owes royalties.
- The privacy page, `PrivacyInfo.xcprivacy` and the answers in App Store Connect have to say that a
  fingerprint goes to Apple.
- When macOS asks for system audio, it shows `NSAudioCaptureUsageDescription` from the two
  Info.plist files, which says that the sound "is never saved or sent anywhere". So do the two
  cards about a missing permission (`PrivacyPermission`). That is true of the sound and not of its
  fingerprint, and somebody who reads it can't tell the difference. A local build already adds what
  song memory keeps, in the dialog, on the card about system audio and in the welcome sheet.
- `com.jonjaques.Synesthia` needs the tick too, and the App Store build `network.client`.

## Window chrome (`WindowChrome.swift`)

SwiftUI's `.windowStyle(.hiddenTitleBar)` still leaves an opaque title-bar
strip. `ChromelessWindow` is an invisible `NSViewRepresentable` whose only
job is to reach the underlying AppKit `NSWindow` and strip it to a pane of
glass: full-size content view, transparent titlebar, hidden title text (that
is what actually removes the strip — the traffic-light buttons stay,
floating over the canvas), drag-anywhere (`isMovableByWindowBackground`),
and a minimum content size so the control pods can always lay out. The
window _title_ is still set (`navigationTitle`) so Mission Control and the
Window menu name a Player's current track.

## Over the canvas (`Chrome/`)

Two pods along the bottom, one for the sound and one for the picture. The gallery takes their place
while it is open. [DESIGN.md](../DESIGN.md) says what they look like and why. All of it is on Liquid
Glass, which only `chromeGlass` in `ChromeStyle.swift` calls for.

`CanvasChrome` is what is open over one window and whether the pods have faded. `AppState` has all of
them, the one in front last, so the menu bar and Settings can open the gallery there. While anything
is open over any canvas, `isTuning` holds the Director back.

**When it goes away** is up to `ChromeIdle`, a value that is told the time. The pods fade after
three seconds without a movement of the pointer (`onContinuousHover` only says something when it
moves), and the pointer goes with them. Not while it rests on one of them, while the options are open
or with VoiceOver or Switch Control, whose users never move a pointer. Whoever turns one of the two on, or
comes to the window with the keyboard, gets the pods back. Voice Control tells no app that it is on, so for
whoever uses that the menu bar has to do. When the canvas goes full screen or comes back from it, the
pointer is somewhere else in the window and nobody says so until it moves. So nothing counts as resting then.

The gallery closes by itself a minute after the last movement, click, scroll or key, so that one that somebody
has forgotten doesn't cover half of the canvas all evening. Also when the pointer is on it: after a click on a
picture it always is. Never with VoiceOver or Switch Control. Whoever only scrolls or clicks doesn't move the
pointer, so `onContinuousHover` says nothing and the gallery has to say it itself (`CanvasChrome.touch`).

Every key that reaches a pod counts as a movement, and while the focus is in one they stay for ten seconds. Not
for good: with macOS's keyboard navigation the focus is in them from the moment the window opens. A jump by
key, from the menu bar or with VoiceOver brings them back too, so that somebody sees where the music went.

**A menu item does what it is for once per press.** macOS sends a shortcut again and again while somebody holds
it down, and ⌘G would open and close the gallery thirty times a second. So what toggles something or sends the
music somewhere goes through `oncePerPress`.

**A menu item that can do nothing is off.** `TransportPresentation.canGo` says for each step along the timeline
whether this Source in this build has one: a file with a Song Map has all of them, but for Next Drop where the
song has no Drop, and one without only the two that go five seconds. A microphone has none, and system audio
only with a connected Player while Remember Songs is on. Nobody tells a menu where the music is, so Next
Section after the last one still beeps. Before the welcome sheet of the first launch is answered, the whole
Playback menu is off, or something would start behind the sheet. So is the pod with the sound, because the
sheet lies over one window and there can be more. `PlaybackMenuTests` read the menus as macOS shows them.

**VoiceOver says what comes up by itself.** `AppState.setStatus` puts up every banner and says it, and the card
for a missing permission says its first line. A banner is gone after eight seconds, and nobody would find
it by then. The welcome sheet lies over the banner, so what is wrong with a file chosen there is in its row, and
said as well. `Announcement` is what is said, and tests read it in place of VoiceOver (`SaidAloudTests`).

### One launch, any number of windows

Every window that opens calls `AppState.onAppear`, and so does one that a click on the Dock icon brings back.
Only the first one is the launch. The others start nothing, or the Demo Track would play again after somebody
has paused it. The welcome sheet is over one canvas only, `AppState.welcomeCanvas`. If it went along with the
window in front, SwiftUI would take it down on one window, and that counts as an answer to it.

**The file from last time** is looked for when somebody wants it: at a launch with Audio File as the Source, on
Play, and when they choose that Source. `LastFile` does that away from the main thread and waits for ten seconds
at the most, because the bookmark can be about a server that doesn't answer. It mounts nothing. If the file
isn't there, the user hears so, and the bookmark stays, because the drive may be plugged in again tomorrow.
While it is missing and Audio File is the Source, the app looks again when a drive comes, when the user comes back
to the app, and on "Choose…" in the pod, which asks for another file only if this one is still away. Whatever
somebody chooses while one of these looks goes on counts more than what it finds. `AppState.fileToPlay` is the
one place that waits for the file on somebody's behalf, and it compares `AppState.choices` afterwards.

- **The file is opened before the Source changes**, away from the main thread as well (`FileSource.fetch`), so
  whatever plays goes on until then. It may have been renamed or taken away since it was found, so one that
  can't be opened is looked for once more by its bookmark.
- **After 0.4 seconds the pod says "Looking for Song.caf…"**, and VoiceOver as well. "Choose…" asks for another
  file at once while it says so, and also once a look has run into its ten seconds. That look may still be
  going on, and another one would only stand in line behind it. If it finds the file after all, that counts.

### The gallery

`Gallery` is a value that knows the order, where the keys are and what a key does. `GalleryGrid`
puts the pictures in as few rows as it can without making them much smaller, and `GalleryLayout` says
how much room there is for them and what fits into the header. All of it is tested with up to 22
visualizers, whatever the registry has, and in every size of window.

- **It mustn't cost the canvas a frame**, and the canvas draws on the same thread. So `Thumbnails`
  decodes the pictures elsewhere, no larger than they are shown. And the cells come in three at a time.
  All 22 at once took SwiftUI 35 ms on an M6, and now the longest step takes about 12. Only the very
  first time after a launch it is up to 30.
- **The arrows come with modifiers** (`.function` and `.numericPad`), so a check for "no modifiers"
  throws them away. ⌘, ⌥ and ⌃ belong to the menu bar. Held down, only the arrows go on: F would mark
  and unmark a visualizer thirty times a second.
- **It stays open after a pick**, and Return on the one that is on keeps that one and closes it. That is a pick
  like any other: the Director may have brought it on, and would take it away again. Esc, ⌘G, ✕ and a click on
  the canvas only close it.
- **The arrows move a cursor of its own**, which isn't VoiceOver's. So every key that moves it or changes
  something says the name of the picture and what is special about it. Not where the arrow also moves the
  focus, as in the next point, because VoiceOver reads whatever gets that (`Gallery.hasToSay`).
- **With macOS's keyboard navigation on, Tab moves the focus as well**, and its ring would stay behind on another
  picture while the arrows move the cursor. So the focus follows the cursor. Where the gallery scrolls, the
  picture may not exist yet, and there the grid takes the focus and the ring goes. No test can turn keyboard
  navigation on, so look at both after a change.

### The timeline

`SongTimeline` makes the marks out of a `SongMap` and says what a click means: the mark that is within
seven points, or else the place itself. So there is one wherever there is a map and nowhere else:

| What plays                         | Where the position comes from                   | A click                        |
| ---------------------------------- | ----------------------------------------------- | ------------------------------ |
| A file, the Demo Track             | `FileSource.position(at:)`                      | `FileSource.jump(to:)`         |
| A remembered song in a local build | the sound, as song memory has recognized it     | an Apple Event to the Player   |
| …while it is paused                | the Player, or where it was (`TrackOnTimeline`) | the same                       |
| …and the Player isn't connected    | the same                                        | nothing, it is only to look at |

The view asks for the position five times a second. Nobody tells it, because nothing about sound is
published to SwiftUI. It goes to a place when the button is let go and not while somebody drags, or a
Player would get an event for every point on the way.

What it shows is what is heard, like the canvas: `songOnTimeline` takes off the way to the ear. Over
AirPlay the line would otherwise pass a Drop two seconds early. A click still goes to the place itself.

**From the keyboard** it is ⌘D, ⌥⌘→ and ⌥⌘←, and ⇧⌘→ and ⇧⌘← for five seconds. Where macOS's keyboard
navigation is on, the line can also have the focus. Then the arrows go from mark to mark, and with ⇧ by
five seconds. `SongTimeline.Step` says where each of them goes.

**A pause while the music is on its way to another place is a pause.** `FileSource.isWanted` is what
somebody has asked for last, and a jump only plays on if that is still so. Its `Playhead` counts the
jumps, because an answer about an older one can come after a newer one.

After a jump the map is there again within a few frames, in a file and with a Player, and the music is
less than 0.1 s from the mark. The Count doesn't jump, because it never does: it bends to the new beat
within two beats, and to the new bar with the next bar line.

### Trying it without the app

`ChromeStage` in the tests puts the real views into a window that nobody sees. It sends keys, clicks and
the pointer as macOS does, and reads the views as VoiceOver would. To see them, call `cacheDisplay(in:to:)` on that window's
content view. It draws everything but Liquid Glass. `AppState.madeUp` is the app that goes with it, on
a Mac without any sound hardware. The window has Reduce Motion on, because no animation gets anywhere
while the display is asleep. macOS's keyboard navigation can't be turned on for a test, so with `takesKeys`
the timeline takes the focus as a text field does. While the screen is locked, SwiftUI says nothing about
the pointer, so a test that moves it is called off and the log says why. Run it again with the screen
unlocked before you trust a change to what happens under the pointer.

A view over the canvas needs a width of its own if it has more than a line of text, as
`PermissionCard` does. macOS finds out how small the window can get by offering no width at all, and
words that wrap at every letter made that 2,400 points tall.

## Xcode project configuration

Settings that shape how you _work_ on this codebase — violating these is the
fastest way to break the build (details and history in `CLAUDE.md`):

- **Shader source lives in `.metal` files**, compiled at build time now
  that the Metal Toolchain component is installed — a separate download
  for each Xcode release. (It previously had
  to be a Swift string compiled at launch because the toolchain was missing;
  external plugins may still use that `makeLibrary(source:)` path.)
- **Never hand-edit file references in `project.pbxproj`.** The project uses
  a `PBXFileSystemSynchronizedRootGroup`: any `.swift` file created under
  `Synesthia/` is included automatically. (Editing _build settings_ in the
  pbxproj is fine.)
- **Main-actor by default.** `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
  project-wide: every unannotated type/function is main-actor isolated, so
  `@MainActor` annotations are redundant — instead, _background_ work must
  opt out explicitly (`nonisolated`), as `AudioAnalyzer` and the capture
  callbacks do. Swift language mode is 6, so violations are errors.
- **The `Info.plist` is mostly generated.** The microphone's and Apple Events' usage
  descriptions are `INFOPLIST_KEY_*` build settings. The one for system audio can't be,
  and is in [a file per target](distribution.md#why-there-is-an-infoplist-file).

### Build & run

```bash
xcodebuild -project Synesthia.xcodeproj -scheme Synesthia -configuration Debug build && \
  open ~/Library/Developer/Xcode/DerivedData/Synesthia-*/Build/Products/Debug/Synesthia.app
```
