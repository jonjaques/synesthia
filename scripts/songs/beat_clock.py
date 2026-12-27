"""The Beat Clock, in the form it was tested in. score.py says how well it does. The app's is
Synesthia/Song/BeatClock.swift, and a test compares the two. So a change begins here and goes there.

Music Understanding reads the last 16 seconds of sound again and again. A reading is a list of
beats and one of bar lines, in seconds. A reading can be wrong for a moment, it can count at half
or a third of the tempo, and it finds beats in speech too. The clock keeps one steady grid through
that, so that it can say where the next beats will be, and it stops when nothing confirms it. Once it
is sure, it counts a song in one way, or every picture would double its pace in the middle of a verse.
"""

from dataclasses import dataclass, field

import numpy as np

# The same song counted at the same speed, twice as fast, half as fast, and so on.
RATIOS = (1, 2, 1 / 2, 3, 1 / 3)
BAR_LENGTHS = (2, 3, 4, 5, 6, 7)
# In eleven songs no two readings in a row failed to fit. In speech, 22 did.
LOST = 3
# So many readings in vain, and the next ones come more slowly.
PATIENCE = 10
# The shortest beat. More than three pulses a second would be flashing. Music Understanding counts
# everything from 170 BPM up at half its tempo, so this is for the day when it doesn't.
SHORTEST = 0.34


def fit(beats, count=16):
    """A straight line through the last beats of a reading: [period, time of one beat], or None."""
    b = np.asarray(beats[-count:])
    if len(b) < 6:
        return None
    period = np.median(np.diff(b))
    index = np.round((b - b[0]) / period)
    keep = np.ones(len(b), bool)
    for _ in range(3):
        period, start = np.polyfit(index[keep], b[keep], 1)
        keep = np.abs(b - (index * period + start)) < 0.04
        if keep.sum() < 5:
            return None
    return [period, start]


@dataclass
class BeatClock:
    period: float = None  # seconds per beat; None while the clock doesn't run
    time: float = 0  # when beat `number` is
    number: float = 0
    rival: tuple = None  # a grid that the last reading saw and this clock doesn't have
    agreed: int = 0  # readings in a row that fit this clock
    misses: int = 0  # readings in a row that didn't
    settled: float = None  # the period when it was last sure
    grids: int = 0  # how many grids there have been; `number` starts over with each
    counted: dict = field(default_factory=lambda: dict.fromkeys(RATIOS, 0.0))
    bar_length: dict = field(default_factory=lambda: dict.fromkeys(BAR_LENGTHS, 0.0))
    bar_lines: dict = field(default_factory=lambda: {m: np.zeros(m) for m in BAR_LENGTHS})

    def beat(self, t):
        return self.number + (t - self.time) / self.period

    def when(self, beat):
        return self.time + (beat - self.number) * self.period

    @property
    def confidence(self):
        """From 0 to 1. At 1, more than 99% of the beats were right."""
        return min(self.agreed, 3) / 3 if self.period else 0

    @property
    def beats_per_bar(self):
        return max(BAR_LENGTHS, key=lambda m: (self.bar_length[m], m == 4))

    @property
    def first_of_bar(self):
        """Which beats begin a bar: those with this remainder."""
        return int(np.argmax(self.bar_lines[self.beats_per_bar]))

    def next_reading(self, now):
        """Every second until the clock runs, every two until three readings agree, then every six."""
        if self.period is None:
            return now + (1 if self.misses < PATIENCE else 3)
        return now + (2 if self.agreed < 3 else 6)

    def read(self, beats, bars, end):
        """Takes in one reading of the sound up to `end`."""
        line = fit(beats)
        if line is None:
            self.miss()
            return
        if line[0] < SHORTEST or self.is_settled_on(2 * line[0]):
            line = self.every_second(line, bars)
        elif self.is_settled_on(line[0] / 2):
            line = line[0] / 2, line[1]
        period, start = line
        grid = (period, start + period * round((end - start) / period))  # by the beat nearest the end
        if self.period and self.follow(*grid):
            self.vote(bars)
        elif self.rival and self.is_same_grid(grid, self.rival):
            self.start(*grid)
            self.vote(bars)
        else:
            self.rival = grid
            self.miss()

    def is_settled_on(self, period):
        return self.settled is not None and abs(self.settled / period - 1) < 0.03

    def every_second(self, line, bars):
        """Half of the beats of a reading that is too fast, and always the same half. That is the one this
        clock has, or the one its rival has, or else the one with the bar lines on it."""
        period, start = line
        known = (self.period, self.time) if self.period else self.rival

        def off(half):
            return sum(abs(((t - half[1]) / half[0] + 0.5) % 1 - 0.5) for t in ([known[1]] if known else bars))

        return min((2 * period, start), (2 * period, start + period), key=off)

    def start_over(self):
        """For a new song. `grids` goes on, or whoever counts along would take the next grid for this one."""
        self.period, self.rival, self.settled, self.agreed, self.misses = None, None, None, 0, 0

    def follow(self, period, time):
        """Moves toward a reading that fits, and says whether it did."""
        ratio = self.ratio(self.period, period)
        same_tempo = abs(self.period / period / ratio - 1) < 0.03
        step = 1 / ratio if ratio > 1 else 1  # a reading that counts faster has beats between ours
        nearest = round(self.beat(time) / step) * step
        error = time - self.when(nearest)
        if not same_tempo or abs(error) >= 0.10 * self.period + 0.015:
            return False
        # Toward the reading, not onto it: a jump of the grid is a jump on the screen.
        self.period += 0.5 * (period * ratio - self.period)
        self.time, self.number = time - 0.6 * error, nearest
        self.rival = None
        self.agreed += 1
        self.misses = 0
        if self.settled_count(ratio) == ratio != 1:
            self.start(period, time)
        if self.confidence == 1:
            self.settled = self.period
        return True

    def start(self, period, time):
        self.period, self.time, self.number = period, time, 0
        self.rival, self.agreed, self.misses = None, 0, 0
        self.grids += 1
        self.counted = dict.fromkeys(RATIOS, 0.0)
        self.bar_length = dict.fromkeys(BAR_LENGTHS, 0.0)
        self.bar_lines = {m: np.zeros(m) for m in BAR_LENGTHS}

    def miss(self):
        self.agreed = 0
        self.misses += 1
        if self.period and self.misses >= LOST:
            self.period, self.misses = None, PATIENCE

    @staticmethod
    def ratio(ours, theirs):
        return min(RATIOS, key=lambda r: abs(np.log(ours / theirs / r)))

    @classmethod
    def is_same_grid(cls, a, b):
        """Whether two readings mean the same beats, however they count them."""
        ratio = cls.ratio(a[0], b[0])
        faster = min(a[0], b[0])
        phase = ((a[1] - b[1]) / faster + 0.5) % 1 - 0.5
        return abs(a[0] / b[0] / ratio - 1) < 0.03 and abs(phase) * faster < 0.035

    def settled_count(self, ratio):
        """The way of counting that most readings use, seen from this clock's."""
        for key in RATIOS:
            self.counted[key] *= 0.9
        self.counted[ratio] += 1
        best = max(RATIOS, key=self.counted.get)
        return best if self.counted[best] > self.counted[1] + 1 else 1

    def vote(self, bars):
        """Bar lines wander more than beats do, so they are elected."""
        for key in BAR_LENGTHS:
            self.bar_length[key] *= 0.88
            self.bar_lines[key] *= 0.88
        previous = None
        for bar in bars[-8:]:
            exact = self.beat(bar)
            beat = round(exact)
            if abs(exact - beat) * self.period > 0.06:
                previous = None
                continue
            for length, votes in self.bar_lines.items():
                votes[beat % length] += 1
            if previous is not None and beat - previous in self.bar_length:
                self.bar_length[beat - previous] += 1
            previous = beat
