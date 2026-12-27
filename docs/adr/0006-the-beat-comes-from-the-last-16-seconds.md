# The beat comes from the last 16 seconds, read again and again

Up to 1.4 a picture moved when the bass jumped. That finds one beat in five, 38 ms late, and half
of what it finds isn't a beat. So 2.0 listens. `SongListener` keeps the last 16 seconds of sound in
memory and has Music Understanding, a framework of macOS 27, say where the beats in them are. That
is a Reading, and every few seconds there is another one. The Beat Clock makes one steady grid of
them, which also says where the next beats will be. On the eleven songs we measured, 97% of the
beats it announced were within 35 ms.

It hears files, the Demo Track and audio inputs in every build. It hears system audio only in local
ones ([0005](0005-player-integration-in-local-builds.md)).

## Considered options

Feeding one session of Music Understanding for as long as music plays is what its API suggests. It
answers when the sound ends and not before, and by then it has grown to 136 MB for less than three
minutes. So every Reading is a session of its own.

Finding the beat ourselves was tried twice. A pulse made of the Analyzer's spectrum had 22% of the
beats within 35 ms. A search for the grid that fits the last 12 seconds had 82%.

Drawing what the latest Reading says would do away with the clock. But one in a while is wrong, the
same song is counted at 70 BPM in one and at 140 in the next, and there is a beat in speech too. All
of that would be on the screen as a jump.

With a longer memory a Reading takes longer, 140 ms for 20 seconds in place of 125, and the clock is
later to notice a new song. With a shorter one it is wrong more often: 9% of the Readings of five
seconds are, and 6% of those of eight.

## Consequences

The app keeps sound, which it never did before. It is half a megabyte in memory, for 16 seconds at
the most, and it is gone when the Source changes or another song begins. Nothing is written to disk
and no sound leaves the Mac. The welcome sheet says so. Whoever wants to keep more of it has to change
that sentence and this record. Local builds do, for those who turn on "Remember Songs"
([0007](0007-song-memory-keeps-no-sound.md)), and have another sentence. In a local build with "Ask
Shazam for Names" on, a fingerprint of the last twelve seconds goes to Apple, and the sheet says so
right below that.

A file is read from beginning to end when it is opened, for its Song Map. Its sound is on the Mac
already, and the app keeps the map in memory and none of the sound. The Demo Track comes with its map
and isn't read for one. The clock goes on listening all the same, because a map can be wrong and the
Readings are what notices.

The Beat Clock counts in host time, so every piece of sound has to come with the time of its first
sample. That is why `TapFeed` carries a second ring with the times, and why the Analyzer is told the
time and doesn't ask for it. It also means that a test can play a song through all of it in a few
seconds and get the same beats every time.

It is pulled, like Snapshots ([0001](0001-pull-not-publish.md)). `SongClock` asks the listener once
per frame, on the main thread. The listener is the second object that several threads share, next to
the Analyzer, and it has locks of its own. Nothing slow happens while it holds the one that the
frame loop waits for.

A Reading is late by nature, and a song can end while one is under way. So every song has a number,
and a Reading of another one is thrown away.

What visualizers see isn't the clock but the Count, which follows it and never jumps. Where nobody
listens, Hits move the same Count, so that no visualizer needs a second version.

An update of macOS can change what Music Understanding hears. The tests wouldn't notice, because
their Readings are stored. `make score-clock` asks anew and prints the score.

See `docs/audio-pipeline.md` for how it works and `scripts/songs/README.md` for the songs.
