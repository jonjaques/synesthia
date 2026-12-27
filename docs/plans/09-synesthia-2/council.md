# What the council still objects to

Part of [Plan 9](../09-synesthia-2.md). Three reviewers, Astra 6.3, Fable 5.2 and Gemini Neon
Latest, read the plan four times. In the last round they gave it 8, 9 and 8 out of 10. Fable
approved it. Astra and Gemini wanted changes first. Most of those are in the text now, but the
review ended there, so none of the three has seen them.

This file is for whoever takes a package. Read its entries before you start. How to settle them is
up to you, and [progress.md](progress.md) says what you did. "Done when" stays the contract. If an
entry can't be settled without changing one of those lines, take the plainest way, write it down and
go on.

Jon has decided some of it since, on December 26, 2026. What listens to the Players or is new about
them is behind [a flag](../09-synesthia-2.md#the-flag) that only local builds have, and all
seventeen visualizers are in 2.0. The council hasn't seen the flag,
[the count that follows Hits](../09-synesthia-2.md#without-the-clock) or package 10.

## Still open

### Permission from Spotify and Apple

Packages 0, 4 and 13. Astra, a must.

Not using Spotify's Web API doesn't settle whether Music Understanding may listen to its songs. Jon
has read the terms and says that local builds may. Astra's objection comes back when the flag is to
be lifted. If App Review accepts a build then, that is Apple's answer about its store. It isn't a
permission from Spotify, and only Spotify can give that.

### The gate for the clock is partly luck

Package 0. Fable.

Fable wanted eight of ten songs to pass, and the plan asks for seven. Eight of the eleven measured
songs pass. If that is the true rate, ten new songs miss even the lower gate more than one time in
four. So look at why a song fails before the count decides anything.

### The control for the score has no test

Package 2. Astra.

A clock that finds every second beat, and now and then one in between, used to get 100%. `score.py`
gives it 80% now, which fails. Keep that case as a test when the script moves to `scripts/`. It is one
of those in [`test_judge.py`](../../../scripts/songs/test_judge.py), which `make healthcheck` runs.

### Drawing along may come too early

Package 3. Fable, about the version before.

Fable wanted anything that warms up a simulation to come with the first visualizer that needs it. In
package 3 only a made-up one does. The plan still has it there, in a simpler form that no reviewer
has read and nobody has tried on a slow Mac. It may as well move to Cymatics, the first simulation
in the list. One more thing to know is that 1.4 begins to build at most five seconds and eight beats
ahead, whichever is less. To draw for five seconds, the next one has to be built earlier.

### Song memory carries the most risk

Package 13. Astra and Gemini against Fable.

Astra would put it off before the clock or any of the first twelve visualizers, because it raises
the largest questions about rights and privacy. Gemini wanted it cut. Fable wouldn't let it go,
because for songs from Spotify and Music it is what Music Understanding is for. Jon wants it, behind
the flag. So the questions only have to be answered before the flag is lifted, but the lines about
consent and forgetting stand, because nobody will add them later.

### A surprise Drop on a planned switch

Package 14. Astra.

In a song without a map the Director switches every 16 bars, and that is where Drops like to land. A
Drop is only heard 0.07 seconds later. By then the new visualizer has just come on. By the plan's
rules it plays the Drop and keeps its 20 seconds, but no line of "Done when" asks for that. Test it.

### Voice isn't live

Packages 8 and 16. Fable.

Silk and Marbling are meant to follow the voice. On a first play the instruments follow a new part
of the song after 2 to 7 seconds, as measured on the drums, so `vocal` can only set a mood. What has
to move with a singer takes the middle bands. Shorter Readings would make that 2 to 5 seconds for
[three times the work](measurements.md#who-is-playing), so the plan doesn't use them.

### The last five visualizers

Package 16. Gemini.

It wouldn't file them for 2.0 at all, least of all Lissajous, the only one that needs stereo from
every Source. Jon wants all seventeen, so this one is settled.

### What the flash check proves

Packages 2, 5, 8, 11 and 16. Astra.

It averages the picture over cells and looks at ten seconds at a time. That finds strobes. It
doesn't show that a visualizer conforms to WCAG, so the app, the website and the store listing must
never say so.

### Length

Astra would cut the list of ideas that weren't sketched, and the numbers that stand in the plan and
in measurements.md both.

## Changed after the last round

Nobody but the author has read these answers. Check them with the code open.

| Package | What was wrong                                                                                       | What the plan says now                                                                                         |
| ------: | ---------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
|       0 | One issue held up everything, and the score forgave a clock that wavered                             | A probe per question, and a stricter score. The clock keeps one way of counting                                |
|       1 | `make healthcheck` built two Debug apps into one folder                                              | It builds `Release` and `Direct`                                                                               |
|       2 | The limits could shift when somebody rebuilt the checks                                              | The programs that found them move as they are                                                                  |
|       4 | The clock kept Readings and values of the song before                                                | "A new song" lists what goes. `make test` uses stored Readings                                                 |
|       5 | Nothing in the app could give a Palette the colors of a cover                                        | Both functions get them handed in, and Bars draws its console again                                            |
|       5 | Pulses could grow, and accents went by the number of a beat                                          | A pulse keeps its strength, and `inBar` knows the bar                                                          |
|       6 | With speakers, a frame asked for sound from the future                                               | The clock looks ahead, and Snapshots are the newest there are                                                  |
|       7 | A Drop on a new Section counted twice                                                                | It counts once                                                                                                 |
|       8 | Lissajous could have started before the delay it needs                                               | Package 8 waits for 6 and 7                                                                                    |
|       9 | A Player that hangs would have held up the other, and people from 1.4 had no way to Spotify's covers | A queue per Player and the hosts that package 0 notes. "Show Spotify's covers" waits for the flag to be lifted |
|      12 | A running tap would have needed a new list                                                           | It names both Players by bundle ID                                                                             |
|      13 | Two taps would have run at once                                                                      | One. Songs are only learned while it hears nothing but the Players                                             |
|      14 | A Crossfade ended 1.3 seconds after the bar line, and there was no Cut                               | It ends on the bar line, and the Cut is new                                                                    |
|      18 | 1.4.0 could drop out of the feed, and a price was missing                                            | The feed is checked. The price waits for the App Store                                                         |
