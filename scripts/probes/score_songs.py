"""score_songs.py <folder of score.py> <results.json> [--test-songs <folder>]

Hands every song of the Clock probe to score.py and says how many pass both limits of the plan.
With --test-songs it also compares the beats that the app found with those of steady.py and with the
true ones, for the songs that songs.py wrote into that folder. If one of them fails or is off, so does
this.

A song only counts when somebody has heard the clicks on its beats. The last column is where to look
when one fails, because a song can be at fault as well as the clock:

  clock      the tempo that the clock ended at. Half the song's is fine.
  drift      how far a quarter of the song lies from its own steady grid. Beyond 35 ms the tempo isn't
             steady, and the clock is judged against beats that aren't there.
  off-beat   how strong the places between the beats are, against the beats. Near 100% even an ear
             can take one for the other, and the clock may run half a beat late.
  PASSES AT TWICE THE TEMPO, so with another beat halfway between each two. If the clock ran at
             twice the tempo that somebody looked up, the list gave half of it, and the song deserves
             another try with the double. If not, that can be so too, or the clock is half a beat late.
"""

import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

LIMIT = 90  # percent, for both numbers of score.py
NEEDED, SONGS = 7, 10
OFF = 10  # ms that a beat may be from steady.py's or the true one. It was at most 5.1


def judge(folder, readings, beats):
    """What score.py says, as (announced and right, found after the start) and a note, or no numbers
    and why. Then the tempo that the clock ended at."""
    with tempfile.TemporaryDirectory() as temporary:
        paths = Path(temporary, "readings.json"), Path(temporary, "truth.json")
        paths[0].write_text(json.dumps(readings))
        paths[1].write_text(json.dumps({"beats": beats}))
        run = subprocess.run(
            [sys.executable, Path(folder, "score.py"), *paths], capture_output=True, text=True
        )
    numbers = re.search(r"announced and right ([\d.]+)%, found after \d+ s ([\d.]+)%(.*)", run.stdout)
    if run.returncode or not numbers:
        # score.py leaves with an error when the clock never started, and that is a result.
        return None, (run.stderr or run.stdout).strip().splitlines()[-1], None
    tempo = re.search(r"ends at ([\d.]+) BPM", run.stdout)
    return (float(numbers[1]), float(numbers[2])), numbers[3].strip(", "), tempo and tempo[1]


def passes(numbers):
    return numbers is not None and min(numbers) >= LIMIT


def why(folder, song, numbers, tempo):
    drift = max((abs(q - song["quarters"][0]) for q in song["quarters"]), default=0) * 1000
    notes = [f"clock {tempo} BPM"] if tempo else []
    notes += [f"drift {drift:.0f} ms", f"off-beat {song['offBeat']:.0%}"]
    if song["missing"]:
        notes.append(f"{song['missing']} samples lost")
    if song["isAtTheEdge"]:
        notes.append("tempo looked up is probably wrong")
    if numbers and not passes(numbers):
        beats = song["beats"]
        between = [(a + b) / 2 for a, b in zip(beats, beats[1:])]
        if passes(judge(folder, song["readings"], sorted(beats + between))[0]):
            notes.append("PASSES AT TWICE THE TEMPO")
    return ", ".join(notes)


def compare(folder, song):
    """Says how far the app's beats are from steady.py's and from the true ones, and whether that will do."""
    wav = Path(folder, song["source"] + ".wav")
    run = subprocess.run(
        [sys.executable, Path(sys.argv[1], "steady.py"), wav, str(song["tempo"])], capture_output=True, text=True
    )
    ours, fine = np.asarray(song["beats"]), True
    for name, theirs in (
        ("steady.py", json.loads(run.stdout)["beats"]),
        ("the truth", json.loads(wav.with_name(song["source"] + "-truth.json").read_text())["beats"]),
    ):
        theirs = np.asarray(theirs)
        inside = ours[(ours > theirs[0] - 0.1) & (ours < theirs[-1] + 0.1)]
        off = max((np.abs(theirs - beat).min() * 1000 for beat in inside), default=np.inf)
        print(f"    beats at most {off:.1f} ms from {name}{'' if off <= OFF else ', TOO FAR'}")
        fine = fine and off <= OFF
    return fine


def main():
    folder, results = sys.argv[1:3]
    songs = json.loads(Path(results).read_text())["clock"]
    tests = sys.argv[4] if len(sys.argv) > 4 else None
    judged = passed = broken = 0
    for number, song in enumerate(songs, 1):
        numbers, note, tempo = judge(folder, song["readings"], song["beats"])
        counts = song["source"] == "tap" and song.get("clicksAreRight") is True
        good = passes(numbers)
        judged += counts
        passed += counts and good
        name = "" if song["source"] == "tap" else f" ({song['source']})"
        said = f"{numbers[0]:5.1f}% right, {numbers[1]:5.1f}% found {note}" if numbers else note
        verdict = "passes" if good else "FAILS"
        if song["source"] == "tap" and not counts:
            verdict = "clicks were off, doesn't count"
        reasons = why(folder, song, numbers, tempo)
        print(f"{number:2}. {song['foundTempo']:6.2f} BPM{name}: {said}  {verdict}  [{reasons}]")
        if tests:
            broken += not (compare(tests, song) and good)
    if tests:
        sys.exit(broken > 0)
    print(f"\n{passed} of {judged} songs pass. The plan asks for {NEEDED} of {SONGS}.")
    if judged < SONGS:
        print(f"{SONGS - judged} more to go.")


main()
