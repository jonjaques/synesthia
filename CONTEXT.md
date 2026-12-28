# Synesthia

A macOS music visualizer: it takes sound from one of several places, analyzes it, and draws
it. The language below is the language the code, the docs and the UI should all use — where
they currently disagree, this file is what they should be corrected to.

## Language

### Audio intake

**Source**:
A place audio can come from, as the app drives it — start it, stop it, ask whether it is
running, hear about it dying on its own. There are four; exactly one is active at a time.
_Avoid_: engine, capture, feed, input, backend

**Source Kind**:
Which of the four Sources is selected. The one the user picks in the source menu, at the end of the
Sound Pod.
_Avoid_: source type, mode

**Selectable**:
The Source Kinds that the Welcome offers in a row. The Demo Track is deliberately not one of them,
because it isn't somebody's own music. It has the button below the rows.

**Demo Track**:
The two minutes of music the app brings along and plays itself, over and over. It is a full
Source, last in the source menu and the button in the welcome sheet, and the only one that needs no
Permission at all.
_Avoid_: sample track, built-in track, fallback

**Live**:
Audio is currently flowing into the Analyzer from the active Source. True whether the app is
playing the sound itself (Demo Track, audio file) or listening to sound someone else is
making (system audio, audio input).
_Avoid_: capturing, capture active, recording, running (at app level — see Source)

**Analyzer**:
Where the sound of every Source ends up. Runs the FFT and makes Snapshots. It knows what can be
heard now, and nothing of what comes next. That is what the Listener is for.
_Avoid_: DSP, processor, engine

**Snapshot**:
One frame of analyzed audio, as an immutable value copy. Consumers come and get the one of the
Moment they are about; nothing is ever pushed at them. It stands for the middle of the 43
milliseconds of sound that it was made from, and the Analyzer remembers those of the last three
seconds.
_Avoid_: frame, sample, audio data, buffer

**Band**:
One slice of the spectrum in a Snapshot's fine-grained array.

**Component**:
One of the named registers (sub-bass, low-mid, presence, air, …) a Snapshot summarizes.
Coarser than a Band and named, so a Visualizer can ask for "air" rather than a range.

**Envelope**:
A transient feature that decays smoothly between hits — so a high value means "loud-ish",
not "a hit landed this frame". The rising edge of an Envelope is a **Hit**.
_Avoid_: peak, transient (for the value itself)

**Loudness Normalization**:
The slow auto-gain that adapts the Analyzer's dB mapping to how loud the current Source
happens to be, so a quiet microphone and loud mastered music both land in a useful visual
range without retuning Sensitivity.
_Avoid_: AGC, auto-gain, leveling

**Scope**:
Which apps system audio hears: everything, or only the Players. A choice within that Source,
not a Source Kind of its own. The user sees it as "Listen To".
_Avoid_: filter, mode, app list

### The beat

**Listener**:
Hears the last 16 seconds of a Source, in memory, and has Readings made of them. It hears system
audio only with `PLAYER_INTEGRATION`, and everything else in every build.
_Avoid_: beat detector, recorder (see Recording)

**Reading**:
What Music Understanding says about the last 16 seconds: the beats, those that begin a bar, and
who is playing. There is another one every few seconds, and one in a while is wrong.
_Avoid_: analysis, result, detection

**Beat Clock**:
Says where in the beat and the bar the music is, now and a few seconds ahead. It keeps one steady
grid through all Readings of a song and starts over with the next one.
_Avoid_: beat tracker, tempo detector, metronome

**Count**:
The beats so far, as Visualizers get them. It follows the Song Map or the Beat Clock, or the Hits
where there is neither, and never jumps or goes back.
_Avoid_: beat number, phase (for the whole of it)

**Pulse**:
What a beat sets off in a picture, or a Hit as long as nobody knows the beat. It comes at least
340 ms after the last one, because more than three in a second would be flashing.
_Avoid_: flash, beat (for what is seen)

### In time with the ear

**Moment**:
The sound that a frame is about: the one at the ear when the frame is on the glass. Everything in
the frame goes by it. It can be one that hasn't been played yet or one from two seconds ago, and it
never goes back. In code it is a `FrameMoment`. A `SongMoment` is what is known about the music at
that Moment.
_Avoid_: now, timestamp, playhead

**Way to the Glass**:
How long a frame takes from being drawn until somebody sees it. The display says so.
_Avoid_: display latency, lag

**Way to the Ear**:
How long a sound takes from being played until somebody hears it. The output device says so, the
Picture Delay is added to it, and a microphone has none.
_Avoid_: latency, output delay, sync offset

**Picture Delay**:
What the user adds to the Way to the Ear or takes away from it, with a slider in Settings, because
many devices don't say how long they really take. Every device has its own.
_Avoid_: audio offset, calibration, sync

### Rendering

**Visualizer**:
A live GPU object that draws one frame when asked. Only the selected one is kept, apart from
the one it takes over from during a Crossfade, and the next one shortly before the Director
brings it on.
_Avoid_: effect, scene, mode, renderer

**Descriptor**:
The static value that describes a Visualizer — its identity, its user-facing name and
tagline, its colors, its Options, and how to build it in two steps: its pipelines, then its
textures, buffers and state. Descriptors exist even when their Visualizer does not.
_Avoid_: metadata, config, spec

**Registry**:
The list of Descriptors the app offers, in the order of the menu and the Gallery. The extension point
for a Visualizer that isn't built in.

**Crossfade**:
The second or so in which one Visualizer gives way to another and both draw. A calm one, with
Reduce Motion, is a plain dissolve. The Director's ends on a bar line, or begins with a Hit where
nobody knows the beat.
_Avoid_: transition, scene change, cut

**Cut**:
A switch without a Crossfade: from one frame to the next another Visualizer has the canvas. Only
the Director makes one, on a Drop that a Song Map has announced, or four bars and more after one
that came as a surprise or too soon.
_Avoid_: hard cut, jump, instant switch

**Director**:
Picks the next Visualizer and the moment for it. Everybody has at least 20 seconds, and by the
time it comes on the next one has drawn along unseen for five. On for a new user, off as soon as
somebody picks a Visualizer by hand. The user sees it as "Change with the Music".
_Avoid_: Automatic Switch (what 1.4 had), auto-rotate, shuffle, slideshow, scene change

**Hidden**, **Favorite**:
A Visualizer that the Director never picks, and one that it picks twice as often. Anybody can
still pick a hidden one by hand. Both are set in the Gallery.
_Avoid_: excluded, disabled, blocked; starred, pinned

**Option**:
One user-tunable control a Descriptor declares. An on/off Option is not a separate kind of
thing — it is an Option whose value is 0 or 1.
_Avoid_: parameter (that is the shader side — see Slot), setting, knob, control

**Slot**:
Which of the shader's fixed parameter positions an Option's value lands in. The one contract
that is written on both the Swift and the shader side and must agree.
_Avoid_: index, parameter index, p-value

**Tuning**:
A user's values for one Visualizer — palette, sensitivity, speed, and its Options. Nothing is
shared between Visualizers; switching restores that Visualizer's own look.
_Avoid_: settings, preferences, config, preset

**Uniforms**:
The per-frame constants handed to every shader: the clock, the Snapshot's features, where the
music is, the Tuning, and the state the host derives so no Visualizer has to keep it itself.

**Afterglow**:
The Snapshot as something large may follow it: its values come up within a moment and go down
slowly, and Sensitivity lifts what is quiet and not what is loud. Apart from that only the Pulse may light up much of a picture.
_Avoid_: smoothing, damping (that is Reduce Motion)

**Music Textures**:
What was to be heard in the last 32 beats, the waveform at its full length and the last moment of both
channels, for a Visualizer that shows more than what is in a Snapshot. The host keeps them and moves them on once a frame. A row of them is a sixteenth
of a beat and doesn't change anymore. They go by the Count, and by the tempo while the Count waits for a Hit.
_Avoid_: history, spectrogram

**Palette**:
One of the color schemes. A Palette belongs to a Visualizer's Tuning, not to the app, and
every Descriptor names the one its Visualizer starts with. Two of them aren't the same
everywhere: **Own** is the colors a Visualizer was designed with, and **Cover** runs through
four colors of the cover that is showing. A Visualizer without colors of its own doesn't offer
the first. The second is offered where Players hand over covers, and while a file with one is open.
_Avoid_: theme

**Render Scale**:
The fraction of the panel's own resolution the drawable is rendered at. Steps down when the
GPU loses frames, and tries the next size up again after a calm spell.

### The song

**Song Map**:
What the app knows about a whole song: its beats, bar lines, Sections and Drops, how loud it is
and who plays when. A file gets one when it is opened, and the Demo Track brings its own. It says
nothing about where in the song the music is, and it can be wrong.
_Avoid_: analysis, song data, timeline

**First Play**:
A song that has no Song Map. The app only knows what it has heard so far, so it hears a Drop
when it comes, and can only guess at a Build.
_Avoid_: unknown song, live analysis

**Position**:
Where in the song the music is, in seconds from its start. A file says so with every block of its
sound. A Player may say so by itself when a Track begins, is paused or goes on, as Spotify does, and
a Connected one when it is asked. A Sighting says so of a song that is remembered.
_Avoid_: time, offset, progress

**Section**:
A part of a song, such as a verse, and what a picture may take a turn on. Every song begins one.
With a Song Map they are the song's own. On a First Play one begins on every Drop, and after 16
bars without one.
_Avoid_: part, segment, phrase

**Drop**:
The beat on which the bass comes back after some time without it. Nearly always it begins a bar.
_Avoid_: climax, chorus

**Build**:
The way to a Drop, on which a song grows. With a capital, because a build without one is a
version of the app.
_Avoid_: riser, build-up

**Song Memory**:
The songs from Music and Spotify that the app knows when they come on again. Of each it keeps a
Song Map and a Signature, and neither sound nor names. Only with `PLAYER_INTEGRATION`, and only for
those who turn on "Remember Songs".
_Avoid_: library, history, cache

**Recording**:
The sound of one Track in memory, from its first second to its last, until its Song Map is made. It
is for Song Memory, at most 12 minutes long, and never written to the disk.
_Avoid_: capture, file

**To learn**, **to recognize**, **to forget**:
What Song Memory does with a song. It learns one that was played whole. It recognizes one when
several Sightings in a row agree. To forget takes all of them, with whatever is under way.
_Avoid_: save, index, match, delete

**Sighting**:
What comes of looking up the last six seconds: a song that is remembered, and a Position in it. One
alone proves nothing.
_Avoid_: match, hit, result

**Energy**:
How much is going on in a song, from 0 to 1: how loud it is next to its loudest, and how much
drums there are. It has nothing to do with Sensitivity.
_Avoid_: intensity, level (for the whole of it)

### Over the canvas

**Pod**:
One of the two pieces of glass along the bottom of the window. The **Sound Pod** has what is
playing, its buttons and the Source. The **Picture Pod** has the Visualizer that is on, which opens
the Gallery, its Options and full screen. They fade when the pointer has been still for three seconds.
_Avoid_: control bar, toolbar, transport

**Gallery**:
All Visualizers at once, each with a picture and its name, in the place of the Pods. Somebody picks
one there, and marks which are Favorites and which are Hidden.
_Avoid_: picker, browser, grid, visualizer menu

**Thumbnail**:
The picture of a Visualizer in the Gallery and in the Picture Pod. It is drawn ahead of time and
lies in the bundle.
_Avoid_: preview, screenshot, poster

**Timeline**:
The line under a song's title that shows where in it the music is, with a tick for each Section and a
dot for each Drop, together its **Marks**. A click goes there. It is made of a Song Map, so a First
Play has none.
_Avoid_: scrubber, progress bar, Song Map (that is what it is made of)

### Media players

**Player**:
An external media app Synesthia can recognize — Music, Spotify. Never the app's own
playback of a file or the Demo Track; those are Sources.
_Avoid_: media player, music app, source. **Never** use for the app's own file playback.

**Track**:
What a Player is playing: title, artist, album, and whether it is playing or paused. The Player may
also say how long it is. A Track that took that long was played whole.

**Now Playing**:
What the Sound Pod shows, in the part that the code and the docs call the badge: the Track from the
winning Player when there is one, what a file says about itself, or the Demo Track. Knowing this costs no Permission. With `PLAYER_INTEGRATION` it can also be
a Name.

**Name**:
What Shazam calls a song that no Player reports, such as one in a browser or on a record: title,
artist, and a link to it. Only with `PLAYER_INTEGRATION`, and only for those who turn on "Ask
Shazam for Names". It lasts as long as the song, and it isn't a Track, because nothing says
whether it is playing or paused.
_Avoid_: match, recognition, result

**Signature**:
What stands for sound when a song is to be found by it, about 180 bytes for every second. ShazamKit
makes it, and it can't be turned back into sound. One of twelve seconds goes to Shazam to ask for a
Name. Song Memory keeps one of every whole song. The user reads "fingerprint".
_Avoid_: hash, sample

**Player Control**:
The opt-in layer that drives a Player directly. It adds transport buttons, the position in
the song and, where there is one to be had, the real cover. Each Player is Connected by
itself, and everything else about Now Playing works without it.
_Avoid_: automation, remote, Apple Events (those are how it works, not what it is)

**Connected**:
A Player that the user has allowed Synesthia to control, with a click on "Connect Music" or
"Connect Spotify". It stays connected when it quits. It ends when the user says no, to macOS
or in Settings, and when macOS has forgotten the permission. Only then does the badge offer it
again.
_Avoid_: linked, authorized, opted in, signed in (there is no account)

**Artwork Tile**:
The square at the leading edge of the Sound Pod. Real cover art when a Connected Player or a file has
it to give; otherwise a gradient sampled from the current Palette at an offset derived from the
album, with the Player's icon in the corner, or without a Player a music note in the middle (a
waveform for a microphone). Never the symbol of the Source, which is at its own button in the same pod.
The gradient is the designed answer, not a placeholder.

### Permissions and first run

**Permission**:
One of the macOS privacy grants Synesthia may need. A Source Kind names the Permission it
requires, or none. For system audio it is System Audio Recording.
_Avoid_: TCC, entitlement, access

**Blocked**:
The active Source can't hear anything for want of a Permission. An audio input doesn't
start without one. System audio is Live all the same and gets only silence. Distinct from a
transient failure: Blocked earns the explainer card, a transient failure earns a banner that
clears itself.

**Welcome**:
The first-run explainer that describes each Source and what it costs before macOS asks for
anything. Nothing plays until it is answered.
_Avoid_: onboarding, intro, first-run wizard

### Distribution

**App Store build**:
The Mac App Store channel. Shows Now Playing, but has no Player Control and sends no Apple
Events at all.

**Direct build**:
The notarized direct-download channel. Adds Player Control and in-app updates.

**Local build**:
What `make run` starts, for whoever works on Synesthia. The only one with
`PLAYER_INTEGRATION`.
_Avoid_: debug build, dev build (for what the flag covers)
