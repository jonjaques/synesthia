import AVFoundation
import AppKit
import SwiftUI

/// First-run explainer, styled after the welcome panes of Apple's own apps:
/// app icon, greeting, one clickable row per audio source stating its value
/// and its permission cost up front, a privacy note, and one button that needs
/// none of it.
///
/// Two jobs, in this order of importance:
///
/// 1. Prove the app works before asking for anything. The default button, which
///    grants nothing, says that it plays the bundled demo track and does so,
///    so the visuals are visibly alive on a machine with zero permissions. An
///    App Review tester who grants nothing must still see the app function —
///    the alternative is a black canvas and a 2.1 "app does not function"
///    rejection. Nothing plays *underneath* this sheet: a first launch that
///    starts making noise before the user has read a word of it is startling,
///    and it buries the explanation under the thing it is explaining.
/// 2. Deliver each permission's value proposition *before* macOS asks for it.
///    Choosing a source here is exactly what triggers the system prompt, so
///    the reasons get read first.
///
/// See docs/app-store-launch-plan.md §B4.
struct WelcomeView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                sourceRows
                    .padding(.top, 24)
                privacyNote
                    .padding(.top, 20)
            }
            .padding(.horizontal, 44)
            .padding(.top, 32)
            .padding(.bottom, 24)
            footer
        }
        // As tall as what it says, which isn't the same in every build.
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { appState.refreshPermissions() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable()
                .frame(width: 68, height: 68)
                .accessibilityHidden(true)
            Text("Welcome to Synesthia")
                .font(.largeTitle.weight(.bold))
                .padding(.top, 14)
            Text("It draws the music you listen to. Where should the sound come from?")
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
        }
    }

    /// The rows carry their own horizontal inset so the hover wash extends
    /// past the text column; the negative padding keeps the text itself on
    /// the page margin.
    private var sourceRows: some View {
        // The sheet used to read the permissions itself, and could promise a source
        // that didn't run. This is the value that everything else goes by.
        let transport = appState.transport

        return VStack(alignment: .leading, spacing: 2) {
            ForEach(AudioSourceKind.selectable) { kind in
                SourceRow(
                    kind: kind, blurb: Self.blurb(for: kind), footnote: transport.footnote(for: kind))
            }
        }
        .padding(.horizontal, -14)
    }

    private var privacyNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .font(.title3)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.whatIsKept(remembersSongs: PlayerIntegration.isOn))
                #if PLAYER_INTEGRATION
                if appState.songNames.asks { Text(SongNames.privacyNote) }
                #endif
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// In an app that can remember songs, or in one that can't.
    static func whatIsKept(remembersSongs: Bool) -> LocalizedStringKey {
        #if PLAYER_INTEGRATION
        if remembersSongs { return SongMemory.privacyNote }
        #endif
        return
            "Synesthia draws with the sound as it arrives and keeps no more than the last 16 seconds of it, in memory. A file you open is analyzed as a whole. All of that happens on your Mac, and nothing is saved or uploaded. The permission for system audio covers sound only, never your screen. [Privacy Policy…](https://synesthia.app/privacy)"
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button {
                appState.completeWelcome()
            } label: {
                // While the demo isn't running yet, this is what starts it.
                Text(appState.firstRunDemoPending ? "Play the Demo Track" : "Done")
                    .frame(minWidth: 240)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)

            Text(
                appState.firstRunDemoPending
                    ? "Two minutes of music that come with the app. You can choose another source at any time."
                    : "You'll find this again in the Help menu."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 44)
        .padding(.top, 8)
        .padding(.bottom, 20)
    }

    private static func blurb(for kind: AudioSourceKind) -> String {
        switch kind {
        case .demo:
            ""
        case .systemAudio:
            "Whatever your Mac plays: Music, Spotify, a browser, a game."
        case .inputDevice:
            "A microphone, an instrument, or an audio interface."
        case .audioFile:
            "A song from your disk, again and again."
        }
    }
}

/// One clickable source row: symbol, name, what it buys, and what it asks
/// for. Clicking selects the source and dismisses the sheet — for permission
/// sources that is what fires the system prompt, right after the pitch. A file
/// is asked for first, and without one the sheet stays and the row says why.
private struct SourceRow: View {
    @Environment(AppState.self) private var appState
    let kind: AudioSourceKind
    let blurb: String
    let footnote: PermissionFootnote?
    @State private var hovering = false
    /// It looks for the file from last time, or has asked for another.
    @State private var isBusy = false
    /// Why there is no file to play. The banner that says so on the canvas would be under the sheet.
    @State private var trouble: String?

    var body: some View {
        Button {
            guard !isBusy else { return }
            (isBusy, trouble) = (true, nil)
            Task {
                trouble = await appState.answerWelcome(with: kind)
                isBusy = false
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.label)
                        .font(.headline)
                    Text(blurb)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let trouble {
                        note(trouble, symbol: "exclamationmark.triangle.fill", color: AnyShapeStyle(.yellow))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let footnote {
                        note(
                            footnote.text, symbol: footnote.symbol,
                            color: footnote.ready ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary)
                        )
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(isBusy ? 0 : hovering ? 1 : 0.45)
                    .overlay {
                        // Most files are found at once, and then nobody sees this. One on a server can take seconds.
                        if isBusy {
                            ProgressView()
                                .controlSize(.small)
                                .transition(.opacity.animation(.easeOut(duration: 0.15).delay(0.3)))
                        }
                    }
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(hovering ? 0.55 : 0), in: .rect(cornerRadius: 12))
        .onHover { hovering = $0 }
        .accessibilityHint(
            kind == .audioFile && !appState.hasFile
                ? "Asks for a file, plays it and closes the welcome window"
                : "Switches to this source and closes the welcome window")
    }

    private func note(_ words: String, symbol: String, color: AnyShapeStyle) -> some View {
        Label {
            Text(words)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .font(.caption)
        .padding(.top, 1)
    }
}
