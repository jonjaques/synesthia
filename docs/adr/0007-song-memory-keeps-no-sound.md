# Song memory keeps a map and a signature, and neither sound nor names

The second time a song plays, the visualizers should know its Drops before they come. A file has a
Song Map for that, made of the whole file. Nobody gives us a file of what Music or Spotify plays. So
in local builds ([0005](0005-player-integration-in-local-builds.md)) the app can remember songs:
while a Track plays it keeps the sound in memory, and when all of it was played, Music Understanding
hears it once. What stays is a file with two things in it, the Song Map and a signature to find the
song by.

It does that only for whoever has turned on "Remember Songs", which also limits system audio to
Music and Spotify.

## Considered options

Going by the title that the Player reports would be simpler than recognizing the sound. But then
there would be a list on the disk of what somebody has heard, with the day of each song. A hash of
the title is no better, because anybody can make the hash of a title and look whether it is there.
And a title doesn't say which recording it is, or where in it the music is. A signature does, to
within 10 ms.

Asking Shazam's own catalog where in a song the music is would do without signatures of our own. It
would tell Apple about every song, and it doesn't know the places that a map needs.

Keeping the sound and analyzing it later, when the Mac has nothing to do, would be a recording of
somebody else's music. This way it is one Track of at most 12 minutes, which are 23 MB, and it is
never on the disk. The next Track begins while the one before is still being analyzed, but only for a
minute at most, because then the analysis is given up.

Learning a Track in parts, over several plays, would also learn those that are always skipped before
the end. It takes sound that is kept from one day to the next, or maps that are glued together, and
a song that is never heard to its end can go without.

Offering it at the first launch was rejected. Nobody can say yes to that before they know what it
is for. The badge offers it after the first Track that was played whole, and whoever has seen that
isn't asked again.

## Consequences

The sentence "It is never saved or sent anywhere" is still true of the sound. But whoever reads it
can't tell that from "nothing is kept". So a local build adds what is kept wherever it says so about
system audio: in the welcome sheet, on the card about the missing permission, and in macOS's own
dialog. The card about the microphone stays as it is, because nothing is kept of that. The apps
people download say what they said before. `scripts/check-build.sh` reads the sentence of the dialog
in the built app, and a test the other two.

The folder is in the app's container, and not in backups. The files have random names, and the only
date they have is when the song was heard last, because the song not heard for longest goes when
there are a thousand. Somebody who has a recording can find out with these files whether it was
heard here. That can't be helped, because it is what they are for.

To forget is to forget at once. When the call returns, the folder is gone, the sound is out of
memory and the analysis has been told to stop. An analysis that comes back all the same finds that
its ticket no longer counts. Turning the switch off forgets too: a switch that leaves a thousand
files behind would be a surprise.

One lookup proves nothing, because songs repeat. So a map waits for two that agree with each other,
with the Player and with the beat that is heard, or for four. That takes 12 to 24 seconds, in which
the Beat Clock does what it does with every other song. The plan wanted two and the Player's word. But
a Player that has just begun a Track is where every song begins, so its word alone can't keep out a
wrong song of the same length.

A map can be wrong, and nobody would hear it from the app. So the Readings of the same sound have to
agree with it before it is kept, and if one of its Drops doesn't come, its file is thrown away and
the song is learned again.

See [Songs that have played before](../audio-pipeline.md#part-5-songs-that-have-played-before) for
how it works.
