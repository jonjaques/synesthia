import SwiftUI

/// Everything about the picture, in one pod: which visualizer is on, which opens the gallery, its options, and full
/// screen. It is made like the pod for the sound, with a picture at the start and two lines next to it.
struct PicturePod: View {
    @Environment(AppState.self) private var appState
    @Bindable var chrome: CanvasChrome
    /// Whether it takes all the room there is, for a narrow window.
    let fills: Bool

    var body: some View {
        let descriptor = VisualizerRegistry.shared.descriptor(id: appState.visualizerID)
        let directs = appState.director.directs(reduceMotion: appState.reduceMotion)

        HStack(spacing: 8) {
            Button {
                chrome.panel = .gallery
            } label: {
                HStack(spacing: 10) {
                    Group {
                        if let descriptor {
                            Thumbnail(descriptor: descriptor, width: PodShape.picture * GalleryGrid.ratio)
                        } else {
                            Color.black
                        }
                    }
                    .frame(width: PodShape.picture, height: PodShape.picture)
                    .clipShape(.rect(cornerRadius: PodShape.pictureCorner))
                    .overlay {
                        RoundedRectangle(cornerRadius: PodShape.pictureCorner)
                            .strokeBorder(.ink(0.16), lineWidth: 0.5)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(appState.transport.visualizerName).font(.headline)
                        // Whoever picks one sees here that it stays.
                        Text(directs ? "Changes with the music" : "Stays on")
                            .font(.subheadline)
                            .foregroundStyle(.ink(0.75))
                    }
                    .lineLimit(1)
                    .fixedSize()
                }
                .padding(PodShape.inset)
                .frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Choose a visualizer (⌘G)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Visualizer")
            .accessibilityValue(
                Text(
                    "\(appState.transport.visualizerName), \(directs ? Text("changes with the music") : Text("stays on"))"
                )
            )
            .accessibilityHint("Opens the gallery")
            .accessibilityAddTraits(.isButton)

            PodDivider()

            Button {
                chrome.toggle(.options)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(ChromeIconButtonStyle())
            .help("Options of \(appState.transport.visualizerName) (⌘I)")
            .accessibilityLabel("Options")
            .popover(isPresented: isShowingOptions, arrowEdge: .top) { OptionsPanel() }

            Button {
                chrome.toggleFullScreen()
            } label: {
                Image(
                    systemName: chrome.isFullScreen
                        ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                )
                .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .help(chrome.isFullScreen ? "Exit full screen" : "Enter full screen")
            .accessibilityLabel(chrome.isFullScreen ? "Exit full screen" : "Enter full screen")
        }
        .chromeForeground()
        .padding(.trailing, PodShape.buttonInset)
        .frame(height: chromePodHeight)
        .chromeGlass(in: .rect(cornerRadius: PodShape.corner), interactive: true)
    }

    private var isShowingOptions: Binding<Bool> {
        Binding(
            get: { chrome.panel == .options },
            set: { if $0 { chrome.panel = .options } else if chrome.panel == .options { chrome.panel = nil } }
        )
    }
}
