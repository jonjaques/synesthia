import AVFoundation
import AppKit
import SwiftUI

/// First-run explainer, styled after the welcome panes of Apple's own apps:
/// app icon, greeting, one clickable row per audio source stating its value
/// and its permission cost up front, a privacy note, and a single Continue.
///
/// Two jobs, in this order of importance:
///
/// 1. Prove the app works before asking for anything. Continue — the default
///    action, and the one that grants nothing — starts the bundled demo track,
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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    sourceRows
                        .padding(.top, 24)
                    privacyNote
                        .padding(.top, 20)
                }
                .padding(.horizontal, 44)
                .padding(.top, 32)
                .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            footer
        }
        .frame(width: 560, height: 680)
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
            Text(
                "Live visuals for whatever you're listening to. Choose where the sound should come from:"
            )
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
        // The sheet used to read the permissions itself, which made it a third
        // answer to "can this source run" and let it promise a source the picker
        // had greyed out. It reads the same value the picker does now.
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
                Text("Continue")
                    .frame(minWidth: 240)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)

            if appState.firstRunDemoPending {
                // The demo isn't running yet, so this is a promise rather than
                // a description: Continue is the no-permissions path, and it
                // has to say so or it reads as "dismiss and get nothing".
                Text("Not sure yet? Continue plays a short demo track — nothing to grant.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else if appState.sourceKind == .demo, appState.isLive {
                Text("The demo track is playing behind this window. Reopen this guide from the Help menu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Button("Play the Demo Track") {
                    appState.playDemo()
                    appState.completeWelcome()
                }
                .buttonStyle(.link)
            }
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
            "Anything your Mac is playing — Music, Spotify, a browser, a game. Track titles appear on their own when a player is recognized."
        case .inputDevice:
            "Live sound from a microphone, an instrument, or an audio interface."
        case .audioFile:
            "Pick an audio file from your Mac and let it loop."
        }
    }
}

/// One clickable source row: symbol, name, what it buys, and what it asks
/// for. Clicking selects the source and dismisses the sheet — for permission
/// sources that is what fires the system prompt, right after the pitch.
private struct SourceRow: View {
    @Environment(AppState.self) private var appState
    let kind: AudioSourceKind
    let blurb: String
    let footnote: PermissionFootnote?
    @State private var hovering = false

    var body: some View {
        Button {
            // Source first: `completeWelcome` starts the demo when nothing was
            // chosen, and this is the choice.
            appState.selectSource(kind)
            appState.completeWelcome()
            if kind == .audioFile, appState.fileURL == nil {
                // Give the sheet a beat to start dismissing before the modal
                // open panel takes over the run loop.
                Task { appState.openFilePanel() }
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
                    if let footnote {
                        Label {
                            Text(footnote.text)
                        } icon: {
                            Image(systemName: footnote.symbol)
                                .foregroundStyle(
                                    footnote.ready ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(hovering ? 1 : 0.45)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(hovering ? 0.55 : 0), in: .rect(cornerRadius: 12))
        .onHover { hovering = $0 }
        .accessibilityHint("Switches to this source and closes the welcome window")
    }
}
