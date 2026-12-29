# App Store Connect metadata

Drafts for every text field in the listing, plus the review notes. Character
limits are enforced by `scripts/check-metadata.py`; run it after editing.

Applies to the **`Release`** configuration only — the Mac App Store build,
which can't control Music or Spotify and sends no Apple Events. Nothing here should
describe a feature that build does not have.

---

## Name

```
Synesthia
```

## Subtitle (≤30)

```
See what your Mac is playing
```

## Category

Primary: **Music**. Already set as `LSApplicationCategoryType =
public.app-category.music`. Secondary: Entertainment.

## Promotional text (≤170)

Editable without a new build — use it for release news.

```
GPU visualizers driven by a live 64-band FFT, from a drive at night to a Yule log. Use system audio, a mic, or a file. Demo track built in, no permissions.
```

## Keywords (≤100)

Comma-separated, no spaces (spaces count against the limit). Avoid repeating
words already in the name or subtitle — Apple indexes those anyway.

```
visualizer,spectrum,equalizer,fft,audio,waveform,metal,gpu,ambient,vj,analyzer,dj,light,screensaver
```

## Description

```
Synesthia turns whatever your Mac is playing into light.

A 64-band FFT runs over the live audio a few dozen times a second, and its
output drives visualizers rendered on the GPU with Metal. Bass moves differently
from treble. Transients hit. It responds to the music rather than just wobbling
along near it.

THE VISUALIZERS

Nebula — a cloud of gas in deep space, lit from inside by young stars. A build
pulls it together, and on the drop a new star is born.

Spectrum Tunnel — flight through a tube whose angular slices are the live
spectrum, loud frequencies pushing the walls inward.

Aurora — northern lights over a winter lake. Beats run along the curtains, and
a drop breaks out of the quietest one as a storm.

Bars — a hi-fi spectrum analyzer at night: LED columns with peak holds, two VU
needles for left and right, and a stereo scope, on a desk that mirrors them.

Holidays — a log fire on Christmas Eve, with lights that run to the beat. On a
drop a log breaks and throws sparks. Burn it natural, or in red and green, blue and silver, green, or violet.

Night Drive — a wet road toward a striped sun, through hills made of the last
few bars you heard. Every beat lights up a line across the road.

Ink — watercolor on wet paper. Five brushes each paint a part of the spectrum,
and on every beat the water surges and carries the color off.

Mycelium — three colonies of living threads, one each for bass, middle and
treble. They find each other, draw into a knot, and burst apart on a drop.

Fireworks — shells that open on the beat over a city by the water. A build
hangs rockets in the sky, and the drop opens them all.

Event Horizon — a black hole with a disk of burning gas, and light bent the
way it really is. Every beat sends a ring out through it.

Cymatics — sand on a metal plate that the music makes ring. Every bar has
another figure, and two hundred thousand grains travel there.

Pulsar — the last eighteen beats as fine lines on black, one behind the other.
The music rises in front and travels away.

Lissajous — an old oscilloscope with three beams, for bass, middle and treble.
Each draws the two strongest notes against each other, and the phosphor glows on.

Silk — a cloth made of light that folds over itself and turns in the dark. The
beat runs along its threads, and a build wrings it into a rope.

Laser Show — a club seen from the crowd. Lasers cut fans and tunnels into the
fog, and on the drop all of them open at once.

Ferrofluid — a mirror-black liquid that stands up in spikes over a magnet. Bass
lifts the middle, treble the rim, and the drop sends all of them up in a wave.

Medusa — glass jellyfish in the deep that swim to the beat. A build puts out the
light from above, and on the drop it comes back with sixty small ones.

Marbling — paint on water that combs pull into hearts, feathers and waves.

Each one has its own palette, sensitivity, speed, and shape controls, and
remembers them separately.

FOUR WAYS TO FEED IT

• Demo track — two minutes of music bundled with the app. Works immediately,
  needs no permission of any kind.
• System audio — anything your Mac plays: a browser tab, a streaming app,
  Apple Music, a game.
• Audio input — a microphone, line-in, or audio interface.
• Audio file — open any audio file from your Mac.

BUILT FOR MACOS

• For Apple silicon, on macOS 27 or later
• Full screen, edge to edge, with controls that fade away when you stop moving
  the pointer
• Renders at your display's full refresh rate while it's in front, including
  120 Hz ProMotion, slows down behind other apps, and stops when it's hidden
• Keeps the display awake while music is playing and you can see the canvas
• Goes from one visualizer to the next in time with the music, or stays on the
  one you pick
• Honors Reduce Motion — damps beat-driven flashing and smooths brightness
• Five palettes, keyboard shortcuts, VoiceOver labels throughout

PRIVATE BY DESIGN

No accounts, no analytics, no networking, no third-party SDKs. Audio is
analyzed in memory and never saved or transmitted. Nothing leaves your Mac.
```

## What's New in This Version

```
First release.
```

## Support and marketing URLs

| Field              | Value                           |
| ------------------ | ------------------------------- |
| Support URL        | `https://synesthia.app/support` |
| Marketing URL      | `https://synesthia.app`         |
| Privacy Policy URL | `https://synesthia.app/privacy` |

## Copyright

```
2026 Jon Jaques
```

## Age rating

4+. Nothing in the questionnaire applies: no user content, no web access, no
purchases, no gambling, no contests, no unrestricted web.

## App Privacy answers

**Data Not Collected** — every category. This must stay identical to
`Synesthia/PrivacyInfo.xcprivacy`, which declares no tracking, no collected
data types, and a single `UserDefaults` access (reason `CA92.1`). If one
changes, change both plus the privacy page in the same commit.

## Price

Paid, as a one-time purchase; the amount is undecided (PRODUCT.md has the
commercial model). The site advertises price `0`, which is right for the direct
download only: update `offers`, `ctaHeading` and the hero's spec line in
`web/src/pages/index.astro` before `APP_STORE_AVAILABLE` flips.

---

## Review notes

Paste into the "Notes" field of the submission. Written to pre-empt the two
rejections this app is most exposed to: "does not function" from a reviewer who
grants nothing, and questions about why a music visualizer wants to hear other
apps.

```
Thanks for reviewing Synesthia.

NO PERMISSIONS ARE NEEDED TO SEE THE APP WORK.

Synesthia launches into a welcome sheet explaining the optional audio sources.
Click "Play the Demo Track" — which grants nothing — and it starts playing a
bundled demo track. The visualizer is animating a second later on a machine that has granted
no permission at all, and the app is fully functional from there.

To verify quickly:
  1. Launch the app. A welcome sheet explains the audio sources.
  2. Click "Play the Demo Track". It is two minutes long, builds up for the first
     30 seconds, and repeats.
  3. The canvas is animating in time with the audio. After 30 seconds, when the
     bass comes in, it goes on to another visualizer by itself.
  4. Move the pointer. Click the picture at the lower right (or press Cmd-G) to
     see all visualizers, and pick one. All of them react to the demo track.
  5. The sliders button opens palette and sensitivity controls.
  6. The line under the title of the demo track shows its parts. Click one of the
     two dots to go to where the bass comes in.

No account, no network connection, and no content of any kind is required.

HEARING OTHER APPS (OPTIONAL FEATURE)

If you choose the "System audio" source, macOS asks for System Audio Recording.
Synesthia uses a Core Audio process tap, which carries sound only and has
nothing to do with the screen. The sound is used to compute FFT magnitudes for
the picture and is never stored or transmitted. See SystemAudioTap in the
source.

MICROPHONE (OPTIONAL FEATURE)

Requested only if you select the "Audio input" source, so a mic or line-in can
drive the visuals. The last 16 seconds are held in memory to find the beat, with
Apple's Music Understanding framework, on the Mac itself. Input is never saved,
sent anywhere or played back.

NOW PLAYING NEEDS NO PERMISSION

Synesthia names the track you are listening to in Music or Spotify. It does this
by observing the distributed notifications those apps already broadcast
system-wide — a public API, no entitlement, no prompt, and no request for your
music library. No private frameworks are used; MediaRemote is not linked.

THIS BUILD DOES NOT CONTROL ANY MUSIC PLAYER

Synesthia sends no Apple Events. It has no automation entitlement and no
temporary exception; the code that would send them is compiled out of this build,
which the release script verifies against the built archive. Playback control
and album artwork are absent here by design, and nothing in the app asks for
them.

PRIVACY

No data collection, no analytics, no networking, no third-party SDKs. Audio is
never written to disk or transmitted. The only stored data is local
preferences (chosen visualizer, palette, slider values) and a security-scoped
bookmark to a file the user picked themselves, so it reopens next launch.

Happy to answer anything else.
```
