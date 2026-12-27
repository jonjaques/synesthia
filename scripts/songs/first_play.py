"""first_play.py <song.wav> <readings.json> [<out.json>]: what the app knows about a song it never heard.

Prints every Drop when it is known. The file holds every value 60 times a second, and pictures are
drawn from it. `analyze <song> 16 1` writes the readings.

Everything happens in the order of time. Readings arrive a quarter of a second after their sound,
and nothing looks ahead. The classes are the reference for the ones in the app.
"""

import json
import sys
import wave

sys.dont_write_bytecode = True

import numpy as np
from beat_clock import SHORTEST, BeatClock

FRAME = 1 / 60
DELAY = 0.25  # from the end of a reading's sound to its result
FIRST = 0.06  # less sound than that says nothing about the bass
FAR = -90  # dB
SILENCE = -60  # dB, for ten seconds, and what comes next is a new song


class DropEar:
    """Hears the bass go and come back. Takes its level, 30 to 150 Hz, in dB, once per beat.

    A Drop is the beat on which the bass comes back, nearly as loud as the song gets. On a bar line
    it has to be 6 dB louder than on any beat of the four bars before. On other beats it takes
    12 dB, because the clock may be wrong about the bar. Another one can't come for eight bars. A
    build is the time the bass stays away.
    """

    def __init__(self):
        self.beats = []
        self.loudest = FAR
        self.since_drop = 0
        self.with_bass = 0
        self.without_bass = 0

    def hears_drop(self, level, bar, on_bar_line):
        """`level` is the average since the beat, and `bar` the number of beats in one."""
        before = self.beats[-4 * bar :]
        if len(before) < 4 * bar or self.since_drop < 8 * bar:
            return False
        if level < max(before) + (6 if on_bar_line else 12) or level < self.loudest - 8:
            return False
        self.since_drop = 0
        return True

    def end_beat(self, first_half, whole):
        # As loud as its first half, or the tail of a kick would make the next one look like a jump.
        level = max(first_half, whole)
        self.beats.append(level)
        self.loudest = max(self.loudest - 0.025, level)
        self.since_drop += 1
        if level > self.loudest - 8:
            self.with_bass += 1
            self.without_bass = 0
        else:
            self.without_bass += 1

    def build(self, bar, period):
        """0.38 after 12 seconds and never above 0.6. In seconds, because the clock may count at half
        tempo. After 32 bars it isn't a build but the way the song goes on."""
        # Bass that was never there can't stay away, so a song without any never builds.
        if self.with_bass < 4 * bar or not 1 <= self.without_bass / bar <= 32:
            return 0
        return 0.6 * (1 - np.exp(-self.without_bass * period / 12))


class Energy:
    """How much is going on: half loudness of the last two bars, 18 dB down from the loudest so
    far, and half drums from the last reading. Both come late, so a Drop counts as full for four bars.
    Where nobody listens there are no drums to go by, and it is loudness alone."""

    def __init__(self):
        self.loudest = None

    def now(self, level, drums, bars_since_drop, passed):
        self.loudest = level if self.loudest is None else max(self.loudest - passed * 0.1 / 60, level)
        loud = np.clip(1 + (level - self.loudest) / 18, 0, 1)
        heard = loud if drums is None else 0.5 * loud + 0.5 * drums
        return max(heard, 1 - bars_since_drop / 4)


class Count:
    """The beats and bars that visualizers see. It follows the clock, and its beats never jump or go back.

    On a new grid it goes for the next beat or the last one, whichever is sooner done, up to 25% faster
    or slower. That takes two beats at most, and four in a fast song, because no two beats may come
    closer than 340 ms. When the bar line moves, the bar in progress gets longer or shorter.
    """

    def __init__(self):
        self.beats = 0.0
        self.beat_in_bar = 0
        self.bar = 0
        self.offset = 0
        self.grid = 0
        self.period = 0.5

    def step(self, clock, t, passed):
        """Goes on by one frame, and says whether a beat began in it."""
        before = np.floor(self.beats)
        if clock.period is None:
            self.beats += passed / self.period  # goes on at the last tempo
        else:
            fastest = min(1.25, clock.period / SHORTEST)
            if clock.grids != self.grid:
                self.grid = clock.grids
                ahead = self.beats - clock.beat(t)
                last, following = np.floor(ahead), np.ceil(ahead)
                sooner = (following - ahead) * 0.25 < (ahead - last) * (fastest - 1)
                self.offset = int(following if sooner else last)
            self.period = clock.period
            tempo = passed / clock.period
            self.beats += np.clip(clock.beat(t) + self.offset - self.beats, 0.75 * tempo, fastest * tempo)
        new_beat = np.floor(self.beats) > before
        if new_beat:
            number = int(np.floor(self.beats)) - self.offset
            if clock.period is None:
                line = self.beat_in_bar >= 3
            else:
                line = number % clock.beats_per_bar == clock.first_of_bar
            self.beat_in_bar = 0 if line else self.beat_in_bar + 1
            self.bar += line
        return new_beat

    def begin_section(self):
        """A Section begins on a multiple of four bars. So what changes every four bars does it when the
        music does."""
        self.bar = -(-self.bar // 4) * 4


def biquad(x, b, a):
    y = np.empty_like(x)
    p = q = 0.0
    for i, v in enumerate(x):
        y[i] = b[0] * v + p
        p = b[1] * v - a[1] * y[i] + q
        q = b[2] * v - a[2] * y[i]
    return y


class Sound:
    """How loud the bass, and everything, is between two moments. Nothing here knows the future."""

    def __init__(self, path):
        with wave.open(path) as song:
            rate, channels = song.getframerate(), song.getnchannels()
            x = np.frombuffer(song.readframes(song.getnframes()), "<i2").astype(np.float64) / 32768
        x = x.reshape(-1, channels).mean(axis=1)
        self.length = len(x) / rate
        self.all = self.sums(x), rate
        # Down to about 1 kHz first, which costs 4 ms. Then fourth-order filters at 30 and 150 Hz.
        fewer = max(1, round(rate / 1000))
        taps = np.hanning(fewer * 8 + 1)
        low = np.convolve(x, taps / taps.sum())[: len(x)][::fewer]
        rate /= fewer
        for kind, frequency in (("high", 30), ("low", 150)):
            for q in (0.541, 1.307):
                w = 2 * np.pi * frequency / rate
                alpha, cosine = np.sin(w) / (2 * q), np.cos(w)
                side = (1 + cosine) / 2 if kind == "high" else (1 - cosine) / 2
                middle = -(1 + cosine) if kind == "high" else 1 - cosine
                b, a = np.array([side, middle, side]), np.array([1 + alpha, -2 * cosine, 1 - alpha])
                low = biquad(low, b / a[0], a / a[0])
        self.low = self.sums(low), rate

    @staticmethod
    def sums(x):
        return np.concatenate([[0], np.cumsum(x**2)])

    @staticmethod
    def level(source, start, end):
        sums, rate = source
        a, b = max(int(start * rate), 0), min(int(end * rate), len(sums) - 1)
        return 10 * np.log10(max((sums[b] - sums[a]) / max(b - a, 1), 1e-9))

    def bass(self, start, end):
        return self.level(self.low, start, end)

    def loudness(self, start, end):
        return self.level(self.all, start, end)


def listen(sound, readings, tracks=()):
    """Yields (values, Drop) for every frame. Drop is None, or (its beat, build before it). `tracks` is
    when a Player says that a new song began."""
    clock, ear, energy, count = BeatClock(), DropEar(), Energy(), Count()
    waiting, due = list(readings), 0
    playing = dict.fromkeys(("vocal", "drum", "bass", "other"), 0.0)
    smooth = {"energy": 0.0, "build": 0.0} | playing
    began, told, drop_at, strength = None, False, -1e9, 0
    section, section_bar, silent = 0, 0, False
    for now in np.arange(0, sound.length, FRAME):
        was_silent, silent = silent, now > 10 and sound.loudness(now - 10, now) < SILENCE
        if silent and not was_silent or any(now - FRAME < track <= now for track in tracks):
            # The count goes on, and a Section begins. Everything known about the old song goes, and so does
            # a reading that still had some of it in its sound.
            clock.start_over()
            ear, energy, began, due = DropEar(), Energy(), None, 0
            playing, drop_at = dict.fromkeys(playing, 0.0), -1e9
            waiting = [reading for reading in waiting if reading["start"] >= now - FRAME]
            count.begin_section()
            section, section_bar = section + 1, count.bar
        while waiting and waiting[0]["end"] + DELAY <= now:
            reading = waiting.pop(0)
            if reading["end"] >= due - 0.01:
                clock.read(reading["beats"], reading["bars"], reading["end"])
                due = clock.next_reading(reading["end"])
                playing = {name: reading.get(name, 0) for name in playing}
        new_beat = count.step(clock, now, FRAME)
        drop = None
        if clock.period:
            number = np.floor(clock.beat(now))
            beat, half = clock.when(number), clock.period / 2
            # When the grid moves, a beat can turn up twice. It counts once.
            if began is None or beat - began > half:
                if began is not None:
                    ear.end_beat(sound.bass(began, began + half), sound.bass(began, beat))
                began, told = beat, False
            bar = clock.beats_per_bar
            if not told and FIRST <= now - began <= half:
                before = ear.build(bar, clock.period)
                on_bar_line = number % bar == clock.first_of_bar
                if ear.hears_drop(sound.bass(began, now), bar, on_bar_line):
                    told, drop, drop_at = True, (began, before), count.beats
        bars_since_drop = (count.beats - drop_at) / clock.beats_per_bar
        # Without the song's own Sections, one starts at every Drop, or after 16 bars. The Drop is known a
        # little late, so it can find that one has just begun on its bar line. That one is its own.
        if drop and count.bar > section_bar or count.bar - section_bar >= 16:
            count.begin_section()
            section, section_bar = section + 1, count.bar
        two_bars = 2 * clock.beats_per_bar * count.period
        drums = playing["drum"] if readings else None
        target = playing | {
            "energy": energy.now(sound.loudness(now - two_bars, now), drums, bars_since_drop, FRAME),
            "build": ear.build(clock.beats_per_bar, clock.period) if clock.period else 0,
        }
        for name in smooth:
            time = 0.05 if drop or bars_since_drop < 1 else 0.4
            smooth[name] += (target[name] - smooth[name]) * (1 - np.exp(-FRAME / time))
        # Nothing timed by the beat gets stronger than this. Zero means there is no beat. It changes with a
        # beat or a Drop, so that no pulse grows after it has begun.
        if new_beat or drop:
            sure = 1 if clock.confidence == 1 else 0.5
            strength = sure * (0.3 + 0.7 * (1 if drop else smooth["energy"])) if clock.period else 0
        through = min((count.beat_in_bar + count.beats % 1) / clock.beats_per_bar, 0.999)
        values = smooth | {
            "beats": count.beats,
            "period": count.period,
            "bar": count.bar,
            "beat_in_bar": count.beat_in_bar,
            "beats_per_bar": clock.beats_per_bar,
            "bar_phase": through,
            "confidence": clock.confidence,
            "strength": strength,
            "since_drop": min((count.beats - drop_at) * count.period, 99),
            "section": section,
            "section_phase": min((count.bar - section_bar + through) / 16, 0.999),
        }
        yield now, values, drop


if __name__ == "__main__":
    readings = json.load(open(sys.argv[2]))
    frames = []
    for now, values, drop in listen(Sound(sys.argv[1]), readings):
        frames.append(values)
        if drop:
            beat, build = drop
            print(f"Drop at {beat:.2f} s, known {1000 * (now - beat):.0f} ms later, build {build:.2f} before")
    if len(sys.argv) > 3:
        # A tenth of a millisecond for what is a moment, and a thousandth for what is a level.
        exact = ("beats", "period", "bar_phase", "section_phase")
        columns = {
            name: [int(v) if v % 1 == 0 else round(float(v), 4 if name in exact else 3) for v in values]
            for name, values in ((name, [frame[name] for frame in frames]) for name in frames[0])
        }
        with open(sys.argv[3], "w") as file:
            json.dump({"firstPlay": columns}, file, separators=(",", ":"))
