# Audio data is pulled, never published

Analyzed audio does not flow through the app's observable state: the Analyzer holds the
latest Snapshot behind a lock, and the render loop asks for it once per frame. Control state
(which Source is active, which Visualizer is selected, what is playing) is observable and
changes at human speed; audio features change at 60–120 Hz and would invalidate every view
that touched them, at frame rate, forever.

## Considered options

Publishing the Snapshot through `@Observable` is the SwiftUI-native instinct and is what a
reader will assume was tried. It was rejected on cost: the visuals are the only consumer that
needs per-frame data, and it already runs its own display-linked loop, so making SwiftUI
carry the same data buys nothing and costs a re-render per frame.

## Consequences

Up to 1.4 the Analyzer was the one object shared across threads. Since 2.0 there is a
second, the `SongListener` ([0006](0006-the-beat-comes-from-the-last-16-seconds.md)), and
both are pulled from in the same way and lock what they share. In local builds [song
memory](0007-song-memory-keeps-no-sound.md) adds the `TrackRecorder`, its `Recording` and
the `SongStore`. They have locks too, but the render loop never asks them for anything.
Everything else is main-actor, and background work has to opt out explicitly, which is why
`nonisolated` appears on all of these, on the values they hand out and on every audio-thread
callback. Under Swift 6 that is enforced rather than conventional: a closure built in a
main-actor context and handed to AVFAudio traps on its first buffer.

See `docs/architecture.md` for the component map and `docs/audio-pipeline.md` for the funnel.
