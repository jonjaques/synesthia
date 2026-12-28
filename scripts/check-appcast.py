#!/usr/bin/env python3
"""Check that the appcast still has a version for Macs that can't run the current one.

    ./scripts/check-appcast.py build/releases/appcast.xml
    ./scripts/check-appcast.py --self-test      # try the check on made-up feeds

Synesthia 2.0 needs macOS 27. Sparkle offers each Mac the newest version in the feed whose
minimum system it meets, so 1.4.0 has to stay in there for macOS 15 and 26, and nothing newer
may say that it runs on them. `generate_appcast` drops old items by itself: it keeps the three
newest of every minimum system. That is why make-appcast.sh and publish-release.sh both ask.
"""

import sys
import xml.etree.ElementTree as ET

# The last version for macOS 15 and 26 (docs/adr/0004-macos-27-and-apple-silicon-only.md). The site
# has a link to its DMG: LAST_FOR_OLDER_MACS in web/src/consts.ts.
VERSION, BUILD, OLDEST, NEWER_NEED = "1.4.0", 9, "15.0", 27

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def numbers(version):
    """"15.0" as (15, 0, 0), so that it equals "15" and is less than "15.1"."""
    parts = [int(part) if part.isdigit() else 0 for part in version.split(".")]
    return tuple((parts + [0, 0, 0])[:3])


def said(item, name):
    """What an item says about itself. Older feeds have it on the enclosure."""
    enclosure = item.find("enclosure")
    on_enclosure = enclosure.get(SPARKLE + name) if enclosure is not None else None
    return (item.findtext(SPARKLE + name) or on_enclosure or "").strip()


def problems(feed):
    """What is wrong with a feed, in sentences. An empty list means nothing is."""
    try:
        items = ET.fromstring(feed).findall("./channel/item")
    except ET.ParseError as error:
        return [f"it can't be read: {error}"]

    found = []
    last = [it for it in items if said(it, "version") == str(BUILD)]
    if not last:
        found.append(f"{VERSION} (build {BUILD}) is gone")
    for item in last:
        name, system = said(item, "shortVersionString"), said(item, "minimumSystemVersion")
        enclosure = item.find("enclosure")
        url = enclosure.get("url", "") if enclosure is not None else ""
        if name != VERSION:
            found.append(f"build {BUILD} is called {name or 'nothing'}, not {VERSION}")
        # No minimum at all would be right for the old Macs, but then this isn't the item we published.
        if not system or numbers(system) != numbers(OLDEST):
            found.append(f"{VERSION} needs macOS {system or '(nothing said)'}, not {OLDEST}")
        if said(item, "maximumSystemVersion") or said(item, "channel"):
            found.append(f"{VERSION} isn't offered to everybody: it has a maximum system or a channel")
        if not url.endswith(f"/Synesthia-{VERSION}.dmg"):
            found.append(f"{VERSION} is downloaded from {url or 'nowhere'}")
        elif not enclosure.get(SPARKLE + "edSignature"):
            found.append(f"{VERSION} has no signature, so no copy would install it")

    for item in items:
        build, system = said(item, "version"), said(item, "minimumSystemVersion")
        if build.isdigit() and int(build) > BUILD and numbers(system or "0")[0] < NEWER_NEED:
            found.append(
                f"{said(item, 'shortVersionString')} (build {build}) needs macOS {system or '(nothing said)'}, "
                f"so Macs before macOS {NEWER_NEED} would get it instead of {VERSION}"
            )
    return found


def self_test():
    def item(build, name, system, *, url=None, more="", signature='sparkle:edSignature="x"'):
        minimum = f"<sparkle:minimumSystemVersion>{system}</sparkle:minimumSystemVersion>" if system else ""
        return (
            f"<item><sparkle:version>{build}</sparkle:version>"
            f"<sparkle:shortVersionString>{name}</sparkle:shortVersionString>{minimum}{more}"
            f'<enclosure url="{url or f"https://example.com/Synesthia-{name}.dmg"}" {signature}/></item>'
        )

    def feed(*items):
        namespace = SPARKLE.strip("{}")
        return f'<rss xmlns:sparkle="{namespace}"><channel>{"".join(items)}</channel></rss>'

    new, last, older = item(10, "2.0.0", "27.0"), item(9, "1.4.0", "15.0"), item(8, "1.3.0", "15.0")
    on_enclosure = (
        '<item><enclosure url="https://example.com/Synesthia-1.4.0.dmg" sparkle:version="9" '
        'sparkle:shortVersionString="1.4.0" sparkle:minimumSystemVersion="15.0" sparkle:edSignature="x"/></item>'
    )
    # What it is, the feed, and whether it has to pass.
    trials = [
        ("as it should be", feed(new, last, older), True),
        ("1.4.0 alone", feed(last), True),
        ("attributes on the enclosure", feed(new, on_enclosure), True),
        ("1.4.0 for macOS 15, written shorter", feed(new, item(9, "1.4.0", "15")), True),
        ("no items", feed(), False),
        ("only the new version", feed(new), False),
        ("1.4.0 dropped, 1.3.0 left", feed(new, older), False),
        ("1.4.0 with another build number", feed(new, item(8, "1.4.0", "15.0")), False),
        ("build 9 under another name", feed(new, item(9, "1.4.1", "15.0")), False),
        ("1.4.0 for macOS 27", feed(new, item(9, "1.4.0", "27.0")), False),
        ("1.4.0 for macOS 15.4", feed(new, item(9, "1.4.0", "15.4")), False),
        ("1.4.0 without a minimum", feed(new, item(9, "1.4.0", None)), False),
        ("1.4.0 with another file", feed(new, item(9, "1.4.0", "15.0", url="https://example.com/a.dmg")), False),
        ("1.4.0 without a signature", feed(new, item(9, "1.4.0", "15.0", signature="")), False),
        (
            "1.4.0 up to macOS 26 only",
            feed(new, item(9, "1.4.0", "15.0", more="<sparkle:maximumSystemVersion>26.9</sparkle:maximumSystemVersion>")),
            False,
        ),
        ("2.0.0 for macOS 15", feed(item(10, "2.0.0", "15.0"), last), False),
        ("not a feed", "<rss>", False),
    ]
    wrong = [what for what, text, passes in trials if (not problems(text)) != passes]
    for what in wrong:
        print(f"  the check is wrong about: {what}")
    if wrong:
        return 1
    print(f"  right about all {len(trials)} made-up feeds")
    return 0


def main():
    if len(sys.argv) != 2 or sys.argv[1] in ("-h", "--help"):
        print(__doc__.strip())
        return 0 if len(sys.argv) == 2 else 2
    if sys.argv[1] == "--self-test":
        return self_test()
    with open(sys.argv[1], encoding="utf-8") as file:
        found = problems(file.read())
    for problem in found:
        print(f"  {problem}")
    if not found:
        print(f"  {VERSION} (build {BUILD}) is there for macOS {OLDEST} and later")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
