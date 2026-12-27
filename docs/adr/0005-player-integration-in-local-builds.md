# What is new about the Players is in local builds only

Everything in 2.0 that listens to Music and Spotify more closely than 1.4 did, or keeps
something about their songs, is behind a compilation condition, `PLAYER_INTEGRATION`. It is
defined in `Debug` and nowhere else. The apps people download go without until Jon decides
otherwise.

Behind it are the beat clock on system audio, song memory, asking Shazam what is playing, and
Spotify's covers. Not behind it is what 1.4 already had: the badge, the buttons for Music and
Spotify in the Direct build and Music's covers. Neither is the beat clock on files, the Demo
Track and the microphone, nor the choice to hear only Music and Spotify, because that only
leaves sound out.

The reason is what others allow. Spotify forbids "ingesting Spotify Content into a machine
learning or AI model", and Apple's terms for its services forbid software that would "scrape,
copy, or perform measurement, analysis, or monitoring of" what they play. We take both to be
about copying and training. Music Understanding trains nothing, runs on the Mac, and no sound
leaves it. But neither company has confirmed that reading, and an app that goes to other
people is the wrong place to find out.

## Considered options

Leaving it all out until the question is settled would have been simplest. Then nobody could
live with it in the meantime, and the design of the visualizers depends on it: they are made
for a clock.

A setting that is off by default was rejected. Whatever can be turned on has shipped, with its
entitlement and its framework, and "it was off" is a weak answer to somebody who found it with
`strings`. The same argument decided [0003](0003-apple-events-compiled-out-of-the-app-store-build.md).

Using `MUSIC_APP_SOURCE` for it wouldn't do, because the Direct build has that, and this
mustn't be in the Direct build. `DEBUG` is defined in the right places already. But then
lifting the flag would mean going through every `#if DEBUG` and asking which ones were about
the Players.

## Consequences

`PlayerIntegration.isOn` is the one place that asks for the condition. Whatever only decides
something takes the answer as a value, so tests can try both. Code that must not be in a
shipped app at all stands in `#if PLAYER_INTEGRATION`.

A local build is not what others get, and that is easy to forget. The launch argument
`-playerIntegration NO` makes it behave like a shipped one. The reverse doesn't exist: where
the condition isn't defined, the argument does nothing.

`scripts/check-build.sh` looks into the built apps, on every pull request and before every
release. Each thing behind the flag gets a row there that says `Debug` has it and the others
don't.

The test target has to define the condition too. If it didn't, a test inside
`#if PLAYER_INTEGRATION` would compile to nothing and the suite would pass. A test outside the
`#if` compares what the tests were built with to what the app says.

`Debug` signs with an entitlements file of its own, so what gets tried out there can't end up
in a build that ships. The first thing in it is the access groups that Music and Spotify
declare, in place of the exception that the Direct build has.

Asking Shazam is the only part that tells somebody else what is heard: Apple gets a fingerprint.
So it also has a switch, which is off at first, and it doesn't ask while a Player says that it is
playing. A Player that was already playing when the app came up may not have said so yet, and
then Apple gets one of its song.

Song memory is the only part that writes anything down. It has a switch of its own that is off at
first, and [0007](0007-song-memory-keeps-no-sound.md) says what it keeps.

Lifting the flag means defining it in `Direct`, and `Release` when its turn comes, and
changing the rows in the script. What else has to be settled first is under "Lifting the
flag" in the plan for 2.0 (`docs/plans/09-synesthia-2.md`), and in `docs/roadmap.md` once
that plan is done and deleted. What Apple wants from an app that asks Shazam, and which sentences
stop being true, is at the end of [Asking Shazam](../macos-integration.md#asking-shazam-songnames).

Song memory brings two more things that nothing reminds of:

- `AUDIO_CAPTURE_NOTE`, the end of the sentence in macOS's dialog that says what is kept, is a build
  setting that only the project's `Debug` configuration has. A configuration that gets the flag needs
  it too. `scripts/check-build.sh` looks for it with a `case` below the table, which has to expect it
  there as well, or it asks for the sentence that is no longer true.
- It goes by the dates of its own files. `PrivacyInfo.xcprivacy` has to say so, as it does about
  `UserDefaults` (`NSPrivacyAccessedAPICategoryFileTimestamp`, reason `C617.1`).

See `docs/distribution.md` for the matrix of targets and configurations.
