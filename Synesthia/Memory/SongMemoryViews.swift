#if PLAYER_INTEGRATION

import SwiftUI

/// The switch in Settings, and the button that forgets everything.
struct SongMemorySection: View {
    @Bindable var memory: SongMemory
    /// Whether system audio is set to hear nothing but the Players.
    let hearsOnlyPlayers: Bool

    var body: some View {
        Section("Songs") {
            Toggle(isOn: $memory.isOn) {
                Text("Remember Songs")
                Text(
                    "When you have played a song in Music or Spotify to its end, the visualizers know it the next time and can see a Drop coming. For that, Synesthia keeps a fingerprint and a map of its beats on this Mac, but no sound and no title. It listens for songs only while system audio is set to Only Music and Spotify, which this turns on. Turning it off forgets every song."
                )
                if memory.isOn, !hearsOnlyPlayers { Text("Resting, because system audio hears everything.") }
            }
            .toggleStyle(.switch)
            if memory.isOn {
                LabeledContent {
                    // Also while there is none, because one may be on its way.
                    Button("Forget Songs") { memory.forget() }
                } label: {
                    Text("^[\(memory.count) song](inflect: true) remembered")
                }
            }
        }
    }
}

/// Offers it above the badge, once, after the first Track that was played whole. It stays until somebody answers.
struct SongMemoryOffer: View {
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Remember songs?")
                    .font(.headline)
                Text(
                    "Then Synesthia knows the next Drop of a song you have played before. It keeps a fingerprint and a map of the beats of each on this Mac, but no sound and no titles. System audio will only hear Music and Spotify."
                )
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Remember Songs") { answer(true) }
                Button("No Thanks") { answer(false) }
            }
            .font(.callout.weight(.medium))
            .buttonStyle(ChromeLabelButtonStyle(height: 32, cornerRadius: 8))
        }
        .chromeForeground()
        .padding(12)
        .frame(width: 330, alignment: .leading)
        .chromeGlass(in: .rect(cornerRadius: 20))
    }
}

extension SongMemory {
    /// What a local build says where the others say that nothing is saved. On the card about system audio.
    static let permissionNote =
        "The sound stays in memory on your Mac. It is never saved or sent anywhere. With Remember Songs on, Synesthia keeps a fingerprint of each song and a map of its beats."
    /// In the welcome sheet.
    static let privacyNote: LocalizedStringKey =
        "Synesthia draws with the sound as it arrives and keeps no more than the last 16 seconds of it, in memory. A file you open is analyzed as a whole. If you turn on Remember Songs in Settings, a song from Music or Spotify of up to 12 minutes stays in memory while it plays, and after that until Synesthia has made a map of its beats, for a minute at most. It keeps that map and a fingerprint of the song, but not the sound or the title. All of that happens on your Mac, and nothing is uploaded. The permission for system audio covers sound only, never your screen. [Privacy Policy…](https://synesthia.app/privacy)"
}

#endif
