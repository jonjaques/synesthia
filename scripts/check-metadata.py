#!/usr/bin/env python3
"""Check the App Store metadata drafts: Apple's field limits, and what they say.

App Store Connect silently truncates nothing — it just refuses to save — so
catching an over-long subtitle here beats discovering it while filling in the
listing. The description also has to have every visualizer in it and as many
palettes as there are, and no field may say something that was only true of an
older version.

    python3 scripts/check-metadata.py
"""
import re
import sys
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOC = os.path.join(ROOT, "docs", "app-store-metadata.md")
VISUALIZERS = os.path.join(ROOT, "Synesthia", "Visualizers")

# True up to 1.4 and not any more, or never of the App Store build.
FORMER = ["macOS 15", "macOS 26", "Intel", "Universal", "Screen Recording", "ScreenCaptureKit",
          "Switch Automatically", "Shazam"]

# heading fragment -> max length (None = no limit, just report)
LIMITS = {
    "Name": 30,
    "Subtitle": 30,
    "Promotional text": 170,
    "Keywords": 100,
    "Description": 4000,
    "What's New in This Version": 4000,
    "Review notes": None,
}


def sections(text):
    """Yield (heading, first fenced code block) for each ## section."""
    parts = re.split(r"^## ", text, flags=re.M)[1:]
    for part in parts:
        heading = part.split("\n", 1)[0].strip()
        blocks = re.findall(r"^```\n(.*?)^```", part, flags=re.M | re.S)
        yield heading, (blocks[0].rstrip("\n") if blocks else None)


def visualizers():
    """The names in the app's registry, each out of the file of its visualizer."""
    registry = open(os.path.join(VISUALIZERS, "VisualizerRegistry.swift")).read()
    for kind in re.findall(r"^\s*(\w+)\.descriptor,?$", registry, flags=re.M):
        source = open(os.path.join(VISUALIZERS, kind + ".swift")).read()
        yield re.search(r'VisualizerDescriptor\(\s*id: "[^"]+",\s*name: "([^"]+)"', source).group(1)


def palettes():
    """How many the app has, in words."""
    source = open(os.path.join(VISUALIZERS, "Palettes.swift")).read()
    names = re.search(r"static let names = \[(.*?)\]", source, flags=re.S).group(1)
    return "zero one two three four five six seven eight nine ten eleven twelve".split()[names.count('"') // 2]


def main():
    text = open(DOC).read()
    found = {}
    for heading, body in sections(text):
        for key in LIMITS:
            if heading.startswith(key) and body is not None and key not in found:
                found[key] = body

    failures = 0
    for key, limit in LIMITS.items():
        body = found.get(key)
        if body is None:
            print(f"  {key:28s} MISSING")
            failures += 1
            continue
        n = len(body)
        if limit is None:
            print(f"  {key:28s} {n:5d} chars  (no limit)")
        elif n > limit:
            print(f"  {key:28s} {n:5d} chars  OVER LIMIT of {limit} by {n - limit}")
            failures += 1
        else:
            print(f"  {key:28s} {n:5d} chars  ok (limit {limit}, {limit - n} spare)")

    kw = found.get("Keywords")
    if kw:
        if " " in kw:
            print("\n  note: keywords contain spaces — each one costs a character")
        print(f"  keywords: {len(kw.split(','))} terms")

    names = list(visualizers())
    print(f"  visualizers: {len(names)} in the app")
    for name in names:
        if f"\n{name} — " not in found.get("Description", ""):
            print(f"  the description doesn't have {name}")
            failures += 1
    said = re.search(r"(\w+) palettes", found.get("Description", ""))
    if said is None or said.group(1).lower() != palettes():
        print(f"  the description says {said.group(0) if said else 'nothing about palettes'},"
              f" and the app has {palettes()}")
        failures += 1
    for key, body in found.items():
        for words in FORMER:
            if words.lower() in body.lower():
                print(f"  {key} says {words}, which is no longer true")
                failures += 1

    print()
    if failures:
        print(f"{failures} problem(s).")
        sys.exit(1)
    print("All fields within limits, and every visualizer is in the description.")


if __name__ == "__main__":
    main()
