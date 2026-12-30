"""What score.py goes by: which announced beats are right, and how many of the true ones they are.

It stands by itself and does without NumPy, so that `make healthcheck` can run test_judge.py on any Mac.
SynesthiaTests/SongJudge.swift is the same rule in Swift, for `make test` and `make score-clock`.
"""

CLOSE = 0.035  # seconds that a beat may be off. The README says why
START = 10  # seconds until the clock has to run


def pair(announced, true, within):
    """Which announced times are right, when each may be used once, and by how much they are off."""
    right, off = [False] * len(announced), []
    for t in true:
        i = min(range(len(announced)), key=lambda i: abs(announced[i] - t))
        if not right[i] and abs(announced[i] - t) <= within:
            right[i] = True
            off.append(abs(announced[i] - t))
    return right, off


def judge(announced, true):
    """The share of the announced beats that is right, the share of the beats after the start that was
    announced, and whether that is at half tempo."""
    ways = []
    for every, first in ((1, 0), (2, 0), (2, 1)):
        beats = true[first::every]
        right, _ = pair(announced, [beat for beat in beats if beat >= announced[0] - 0.05], CLOSE)
        late = [beat for beat in beats if beat >= START]
        found, _ = pair(announced, late, CLOSE)
        ways.append((sum(right) / len(right), sum(found) / len(late), every == 2))
    return max(ways, key=lambda way: (round(min(way[:2]), 2), not way[2]))
