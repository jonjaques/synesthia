# Probes

Questions that only a person can answer, and a small app that asks them. Synesthia 2.0 was built on
assumptions about each, and nothing that ships waits for the answers. What does is in the
[roadmap](../../docs/roadmap.md#lifting-the-flag). When an answer says otherwise than was assumed, the
code follows it.

```bash
make probes               # build the app and open it
make probes ARGS=events   # the second copy, for step 2
make probes ARGS=check    # everything that needs no person. Asks nothing, plays nothing
```

The app writes numbers, codes and names of keys to a file in its container. It never writes sound or
what was playing. **Copy Results** puts the file on the clipboard.

## In one sitting

It takes about an hour, most of it for the ten songs. You need Spotify, signed in and with something
to play, a song in Music, Bluetooth headphones, something that plays AirPlay, and
[uv](https://docs.astral.sh/uv/) for the scripts. Steps 1 to 5 go on any Mac. Step 6 has nothing to do
with the app and needs a slower Mac than the one that the visualizers were measured on.

1. **Tap.** `make probes`, then the Tap page. macOS asks whether Synesthia Probes may record the
   Mac's sound. Allow it, then press Stop and Start, because the permission only counts for a tap
   made after it. Play one Player at a time.
2. **Apple Events.** With both Players playing, press their buttons. This first copy is signed with
   `scripting-targets` alone, and macOS will probably refuse it without a question. That is a result
   and no mistake. Quit it, run `make probes ARGS=events` and press them again. Now macOS should ask
   once per Player. If it refuses again without asking, it remembers the first copy. Then run
   `tccutil reset AppleEvents com.jonjaques.Synesthia.probes` and try once more. Then try Spotify on
   a podcast episode and on a file of your own.
3. **Notifications.** Stay in the second copy, which may now ask the Players where they really are.
4. **Ear.** On the speakers, over Bluetooth and over AirPlay.
5. **Clock.** Ten released songs with a steady beat, best of different kinds. Anything made with a
   drum machine or a computer is steady. A live drummer isn't. Look the tempo up, because the app only
   searches one BPM around it, and check it against the clicks. Lists sometimes give half the tempo,
   and then every second beat has no click. Then Copy Results, which has steps 1 to 4 too, and
   `make probes ARGS=score`.
6. **Cost.** On the slowest Mac at hand, plugged in and with nothing else running,
   `make visualizers ARGS="--only cost"`. It takes a few minutes.

## What to do with the results

Paste them into the issue for the probes, along with what `score` and step 6 print and the lines
about Spotify's dictionary from `make probes`. If one of those is red, `Probes.entitlements` needs the
groups that it names instead, and so does Synesthia. This is what the results decide.

| Probe         | 2.0 was built on the assumption that                                 | If not                                                                                                                 |
| ------------- | -------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| Tap           | One tap that names both Players hears both, also after they quit     | "Only Music and Spotify" names the helpers that the page lists                                                         |
| Apple Events  | The access groups work, together with `automation.apple-events`      | Player Control goes back to the exception. If they work alone, an App Store build needs one entitlement less           |
| Covers        | All of Spotify's come from `https://i.scdn.co`                       | The other hosts go on the list of those that Synesthia fetches covers from                                             |
| Notifications | Spotify sends length and place, Music at least the length            | Songs without a length aren't remembered, and one without a place takes four lookups                                   |
| Ear           | Core Audio tells the truth                                           | The slider for the delay needs another start. The tap's stamp says whether the safety offset and the buffer count, too |
| Clock         | Seven of ten songs pass both limits                                  | An issue of its own with the numbers. `score` says for each song whether the song or its tempo may be at fault         |
| Cost          | A visualizer may cost 3 ms on the M6, and that leaves room for an M1 | `make visualizers` gets a lower limit than 3 ms, or the picture gets fewer pixels there sooner                         |

## For whoever changes this

- **This folder goes once the issue is answered**, and with it whatever names `probes` in the Makefile
  and in the docs.
- `make probes ARGS=check` fails when the probes themselves are broken. Run it after a change,
  because `make healthcheck` only checks how the files are formatted.
- The app shares no source with Synesthia, so that both can change. `Tap.swift` is a copy.
- `probes.sh` has the folder of the clock's scripts in a variable at its top, `CLOCK`.
- `Steady.swift` is `steady.py` in Swift, because the clicks have to be played against the sound and
  the sound never leaves the memory. `check` compares the two. Judging is left to `score.py`.
- Both copies have the bundle ID `com.jonjaques.Synesthia.probes`, so they share a container and
  macOS's answers, and never touch those of Synesthia.
- Don't read the file in the container from a script. macOS may ask whoever runs it for permission.
  `check` gets its JSON through `open --stdout`.
