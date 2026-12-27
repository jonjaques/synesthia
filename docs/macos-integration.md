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

| Permission                  | Triggered by                                    | Needed for                | On denial                                          |
| --------------------------- | ----------------------------------------------- | ------------------------- | -------------------------------------------------- |
| System Audio Recording      | `AudioDeviceCreateIOProcID` on the tap's device | System audio source       | **nothing**: only zeros arrive → permission card   |
| Microphone                  | `AVCaptureDevice.requestAccess`                 | Audio input source        | `microphoneDenied` error → permission card         |
| Automation → Music, Spotify | a click on "Connect …", for each by itself      | buttons, position, covers | error -1743 → banner, and the badge stops offering |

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

Four things worth knowing before touching it:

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
  store build simply picks the badge up a song late, which is why nothing else in
  the UI depends on it.

`.stopped` is kept distinct from a paused track: players post it when playback
ends altogether, and it means the badge should _go away_ rather than freeze on
the last song. Two players running at once is a real case (Music paused,
Spotify playing), so reports are ranked and whoever is actually playing wins
regardless of who reported last.

### Layer 3: driving the player (`PlayerRemote`)

Apple Events, macOS's decades-old inter-app scripting mechanism. This is the only way
to get at the buttons, the position in the song and the cover, and it is the only part
that costs a permission. It has five files in `Synesthia/Music/`:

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
    Note over App: transport buttons appear in the control pod
```

Codes and no AppleScript, for three reasons. `NSAppleScript` runs on the main thread
only, so one Player that hangs stops the picture. Its timeouts are whole seconds inside
the script. And it compiles against the Player's dictionary, which it has to load
first. The codes come from those dictionaries (`sdef` prints Music's). To support
another Player, add a row to `MediaPlayer` and one to `PlayerDialect`. A test builds
every command for every scriptable Player and fails if one is missing.

**Permission.** The question always arrives one click after somebody asked for exactly
that, never at launch. Every other event is sent with `kAEDoNotPromptForUserConsent`, so
it fails with -1744 instead of asking. Each Player is connected by itself, and the
answer is remembered under `playerControl.<id>`: true, false, or missing as long as
nobody has answered. After a no the badge stops offering. The menus and _Settings ▸
Player Control_ still do, and that is also where a Player is disconnected. 1.4 had one
switch for both (`playerControlEnabled`). If it was on, each Player that macOS already
allows is connected without a question the first time it is seen running.

**Waiting.** A command gets 3 seconds, a question 2 and a cover 8. After that the app
goes on, and says so if it was a button. An event that has spent half of that in the
queue isn't sent any more, or a Player that wakes up would skip through every click that
was made while it hung. Covers have a queue of their own next to the one for everything
else. Music may have to load the cover of a streamed song first, and "Next" must not wait in
line behind that. When the song changes, the cover of the one before is no longer asked for.

**Position.** `followPosition()` keeps `position` up to date for as long as the task that
calls it runs, and the Player is asked once a second only while there is one. A view
calls it from `.task`. Between two reads, `PlayerPosition.seconds(at:)` works out where
the song is, on the clock of `CACurrentMediaTime()`. `jump(to:)` sets it. To compare it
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

### The artwork tile

With no cover art — always in the store build, and for Spotify in everything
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

## Window chrome (`WindowChrome.swift`)

SwiftUI's `.windowStyle(.hiddenTitleBar)` still leaves an opaque title-bar
strip. `ChromelessWindow` is an invisible `NSViewRepresentable` whose only
job is to reach the underlying AppKit `NSWindow` and strip it to a pane of
glass: full-size content view, transparent titlebar, hidden title text (that
is what actually removes the strip — the traffic-light buttons stay,
floating over the canvas), drag-anywhere (`isMovableByWindowBackground`),
and a minimum content size so the control pods can always lay out. The
window _title_ is still set (`navigationTitle`) so Mission Control and the
Window menu name the current track.

The floating controls themselves use the "Liquid Glass" material
(`.glassEffect`, behind the `chromeGlass` modifier in `ContentView.swift`)
and auto-hide after 3 s of pointer stillness
(`onContinuousHover` only fires on actual movement, so a resting cursor
lets the timer run out; hovering a pod or having the options popover open
pins the chrome visible).

## Xcode project configuration

Settings that shape how you _work_ on this codebase — violating these is the
fastest way to break the build (details and history in `CLAUDE.md`):

- **Shader source lives in `Shaders.metal`**, compiled at build time now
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
