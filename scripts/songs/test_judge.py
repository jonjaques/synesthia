"""test_judge.py: whether the score can tell a good clock from a bad one. `make healthcheck` runs it.

The limits in the plan are 90% for released songs and 95% for the test songs, in both numbers.
"""

import sys
import unittest

sys.dont_write_bytecode = True

from judge import judge

# Drum and bass at 178 BPM, which the clock counts at half its tempo.
TRUE = [0.4 + i * 60 / 178 for i in range(256)]


def with_some_between(every):
    """Every second beat, and with every so many of those the one after it as well."""
    return [beat for i, beat in enumerate(TRUE) if i % 2 == 0 or i % (2 * every) == 1]


class Judge(unittest.TestCase):
    def score(self, announced):
        right, found, _ = judge(announced, TRUE)
        return min(right, found)

    def test_every_beat(self):
        self.assertEqual(judge(TRUE, TRUE), (1, 1, False))

    def test_half_the_tempo_is_as_good(self):
        self.assertEqual(judge(TRUE[::2], TRUE), (1, 1, True))
        self.assertEqual(judge(TRUE[1::2], TRUE), (1, 1, True))

    def test_now_and_then_a_beat_in_between(self):
        # This one used to get 100%, because all of its beats are true and none of every second one is
        # missing. But the picture that follows it stumbles.
        self.assertAlmostEqual(self.score(with_some_between(4)), 0.8, places=2)
        self.assertLess(self.score(with_some_between(8)), 0.9)

    def test_changing_its_mind_halfway(self):
        half = len(TRUE) // 2
        self.assertLess(self.score(TRUE[:half:2] + TRUE[half + 1 :: 2]), 0.6)
        self.assertLess(self.score(TRUE[:half] + TRUE[half::2]), 0.8)

    def test_guessing(self):
        # Twice as many beats as there are, and 40 ms too late.
        self.assertLess(self.score([t for beat in TRUE for t in (beat, beat + 0.17)]), 0.6)
        self.assertEqual(self.score([beat + 0.04 for beat in TRUE]), 0)

    def test_saying_too_little(self):
        self.assertLess(self.score([beat for beat in TRUE if beat > 30]), 0.8)


if __name__ == "__main__":
    unittest.main()
