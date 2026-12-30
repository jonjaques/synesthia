# Music is not an audio Source

There is no "Music app" Source and there will not be one. Recognizing what a Player is
playing is a layer over the system-audio Source, not a Source of its own — so the user picks
_where the sound comes from_, and the badge fills in on its own when Synesthia recognizes the
Player producing it.

## Considered options

A `musicApp` Source existed and was removed. It was never a distinct audio path: Music
exposes no audio stream, so it went through the same ScreenCaptureKit tap as system audio and
differed only in the label. What it did do was force the user to know which of two
identical-sounding options to pick, and pick wrong.

## Consequences

`AppState.migrated(_:)` rewrites a stored `musicApp` selection to `systemAudio`, and must
stay for as long as anyone might launch a version predating the change. Detection is scoped
to the system-audio Source deliberately — a Spotify badge over a live microphone feed would
be a lie, so `detectedPlayer` returns nil for every other Source.

## What 2.0 adds

System audio can hear everything or only Music and Spotify. That isn't the `musicApp` Source
again. That one sounded the same as system audio, and this hears less: no message sounds, no
calls, no browser. It became practical with macOS 26, where a tap can name apps by bundle ID and
take them in whenever they start.

It is still not a Source. Two entries in the source menu that both say where the Mac's sound
comes from would bring back the old question of which one to pick. So it is a choice within
system audio (`SystemAudioScope`), it starts out at everything, and whoever never opens it
loses nothing.

See `docs/macos-integration.md` for the three layers of Player integration.
