# macOS 27 and Apple silicon only

Synesthia 2.0 runs on macOS 27 and on Apple silicon, and has no code for anything older. The
deployment target is 27.0, both apps are built for arm64 alone, and there is no `#available`
in the source. Whoever can't update stays on 1.4.0, which keeps working and gets no more
fixes. The update feed offers every Mac the newest version it can run, so nobody is sent one
that won't start.

What 2.0 is about needs it. It knows where the next beat is from Music Understanding, a
framework that came with macOS 27. On an older Mac the app would be 1.4 with more
visualizers in it.

## Considered options

Keeping 15.0 and leaving the beat out below 27 was the obvious alternative. It means two apps
in one: every visualizer has to look right with the clock and without it on another GPU, and
the parts nobody here can try are the ones most likely to be broken. System audio already
had two paths, a Core Audio tap on 27 and ScreenCaptureKit before that, and the older one
asked people to let a music visualizer record their screen.

A floor of 26 would have dropped people and still needed both paths.

Intel went with it. macOS 27 doesn't run on Intel, so an x86_64 half could never be started.
Without it, Nebula and Spectrum Tunnel can count on what every Apple GPU does, which is
keeping a target in tile memory and reading it back in the same pass.

## Consequences

A new API can be called right away, and a deprecation warning is about code that has a
replacement on every Mac we support. Several of AVFAudio's calls turned out to be deprecated
the moment the floor moved.

`chromeGlass` stays although its fallback is gone and it is one line now. It is the one place
that says what the chrome is made of.

`scripts/check-build.sh` fails an app that doesn't say 27.0 and arm64. Going back below 27
would mean bringing ScreenCaptureKit back out of the history, not changing a number.

See `docs/audio-pipeline.md` for the tap and `docs/rendering.md` for what the visualizers do
in tile memory.
