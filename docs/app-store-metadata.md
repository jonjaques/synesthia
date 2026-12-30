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

It takes the sound apart into 64 bands and draws with them on the GPU, with
Metal. Bass moves differently from treble, and the drums hit when you hear them.

THE VISUALIZERS

Nebula — a cloud of gas in deep space, lit from inside by young stars.
Spectrum Tunnel — a flight through rings of glass, one for every beat.
Aurora — northern lights over snow and a still lake.
Bars — a hi-fi spectrum analyzer at night, with two VU needles and a stereo scope.
Holidays — a log fire on Christmas Eve, with lights that run to the beat.
Night Drive — a wet road toward a striped sun, through hills made of the last few bars you heard.
Event Horizon — a black hole with a disk of burning gas. Every beat sends a ring out through it.
Silk — a cloth made of light that folds over itself. A build wrings it into a rope.
Cymatics — sand on a metal plate. Two hundred thousand grains travel from figure to figure, in time with the bars.
Fireworks — shells that open on the beat over a city by the water.
Mycelium — three colonies of living threads. A build draws them into a knot, and the drop throws them apart.
Ink — watercolor on wet paper, by five brushes that each paint a part of the spectrum.
Ferrofluid — a mirror-black liquid. Bass pulls up the spikes in the middle, treble those at the rim.
Pulsar — the last eighteen beats as fine lines on black. The music rises in front and travels away.
Kaleido — a mandala that grows another ring of petals on every beat.
Laser Show — a club seen from the crowd. On the drop all the lasers open at once.
Medusa — glass jellyfish in the deep that swim to the beat, each with a sound of its own.
Marbling — paint that falls on water with the beat, combed into hearts, feathers and waves.
Murmuration — a flock of starlings that folds and pours over a winter sunset.
Cathedral — a nave without an end, and the music shines through its windows.
Lissajous — an old oscilloscope that draws every interval as a figure.
Rain — city lights through a wet window. Every beat runs down the street.

Each one has its own palette, sensitivity, speed, and shape controls, and
remembers them separately.

YOUR OWN SONGS

Open a file, and Synesthia reads the whole song first. It knows the beats, the
sections and the drops before they come. A timeline shows the sections and drops.
With a microphone it finds the beat after some seconds. With system audio the
picture follows the drums and the bass as they come.

FOUR WAYS TO FEED IT

• Demo track — two minutes of music bundled with the app. Works immediately,
  needs no permission of any kind.
• System audio — anything your Mac plays: a browser tab, a streaming app,
  Apple Music, a game. Or only Music and Spotify, without the sound of messages.
• Audio input — a microphone, line-in, or audio interface.
• Audio file — open any audio file from your Mac.

BUILT FOR MACOS

• For Apple silicon, on macOS 27 or later
• Full screen, with controls that fade away
• Draws at your display's full rate, 120 Hz ProMotion included, slows down behind
  other apps, and stops when it's hidden
• Keeps the display awake while music is playing and you can see the canvas
• A gallery to pick from, with favorites
• Goes on to the next visualizer in time with the music, or stays on your pick
• Honors Reduce Motion — damps beat-driven flashing and smooths brightness
• Seven palettes, one of them made of the colors of your file's cover
• Keyboard shortcuts and VoiceOver labels throughout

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
download only: update `offers` and "Free." in the hero in
`web/src/pages/index.astro`, `SITE.description` in `web/src/consts.ts`, and
"Synesthia is free" in `web/src/pages/support.astro`, before
`APP_STORE_AVAILABLE` flips.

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

If you choose the "System Audio" source, macOS asks for System Audio Recording.
Synesthia uses a Core Audio process tap, which carries sound only and has
nothing to do with the screen. The sound is used to compute FFT magnitudes for
the picture and is never stored or transmitted. See SystemAudioTap in the
source.

MICROPHONE (OPTIONAL FEATURE)

Requested only if you select the "Audio Input" source, so a mic or line-in can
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
preferences (such as the visualizer, the palette and the sliders) and a security-scoped
bookmark to a file the user picked themselves, so it reopens next launch.

Happy to answer anything else.
```
