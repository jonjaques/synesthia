import SwiftUI

/// The song in the pod: its cover, its name, and where in it the music is. Without a map, the second line is who made it.
/// Where nobody knows what is playing, it says what there is to do about that.
struct HeardSong: View {
    @Environment(AppState.self) private var appState
    /// What the pod has been drawn with.
    let given: NowPlayingInfo
    let palette: PaletteSwatch
    let showsAlbum: Bool
    /// Whether the Source is named below what there is to do.
    let showsSource: Bool
    /// At most. A timeline takes what the pod has, a name only what it needs.
    let timelineWidth: CGFloat
    let isVisible: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    /// Where a click would go, while the pointer is over the timeline.
    @State private var target: SongTimeline.Target?

    /// In seconds. On the Demo Track that is about a point per step on the widest timeline, and less on a longer song.
    private static let pace = 0.2

    var body: some View {
        // It asks, like everything about sound. Nobody would tell it when a map is there or the music somewhere else, nor
        // whether system audio brings something or only silence.
        TimelineView(.animation(minimumInterval: Self.pace, paused: !isVisible)) { _ in
            let info = given.isNamed ? given : appState.heard
            let song = appState.songOnTimeline(at: CACurrentMediaTime())
            let timeline = song.map { SongTimeline($0.map) }
            link(info) { content(info, hasTimeline: song != nil) }
                // Its name first, although the timeline is on top of it.
                .accessibilitySortPriority(1)
                .overlay(alignment: .bottomLeading) {
                    if let song, let timeline {
                        SongTimelineView(
                            timeline: timeline, position: song.position, canJump: song.canJump,
                            target: $target,
                            jump: { appState.jump(to: $0) }, go: { appState.go($0) }
                        )
                        .frame(height: SongTimelineView.height)
                        .padding(.leading, PodShape.inset + PodShape.picture + 10)
                        .padding(.trailing, PodShape.inset)
                        .padding(.bottom, PodShape.inset + 1)
                    }
                }
                // A paused song still has its place, but it shouldn't be as loud as one that moves the canvas.
                .opacity(
                    info.isPlaying || !info.isNamed || target != nil
                        ? 1 : contrast == .increased ? 0.85 : 0.62
                )
                .animation(.easeInOut(duration: 0.25), value: info.isPlaying)
        }
    }

    private func content(_ info: NowPlayingInfo, hasTimeline: Bool) -> some View {
        HStack(spacing: 10) {
            ArtworkTile(
                info: info, palette: palette, size: PodShape.picture, cornerRadius: PodShape.pictureCorner)
            VStack(alignment: .leading, spacing: 1) {
                if hasTimeline {
                    // One line for all of it, because the other one is the timeline's. It says where a click would go
                    // as long as the pointer is there.
                    Group {
                        if let target {
                            Text(SongTimeline.name(of: target)).font(.headline)
                        } else {
                            // Rather no artist than half of one.
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(info.title).font(.headline)
                                    Text(info.artist).font(.subheadline).foregroundStyle(.ink(0.75))
                                }
                                Text(info.title).font(.headline)
                            }
                        }
                    }
                    .frame(minWidth: 120, maxWidth: timelineWidth, alignment: .leading)
                    Color.clear.frame(maxWidth: timelineWidth).frame(height: SongTimelineView.height)
                } else {
                    Text(info.title).font(.headline)
                    if info.isNamed || showsSource { maker(info) }
                }
            }
            .lineLimit(1)
        }
        .padding(PodShape.inset)
        // Not only where something is drawn, or a click between the lines goes through.
        .contentShape(.rect)
    }

    /// Artist and album on one line, the album dimmer. An album that wouldn't fit stays away as a whole: what a long
    /// artist leaves of the line is often one cut letter. The tooltip has all of it.
    private func maker(_ info: NowPlayingInfo) -> some View {
        ViewThatFits(in: .horizontal) {
            if showsAlbum, !info.album.isEmpty, !info.artist.isEmpty {
                HStack(spacing: 5) {
                    Text(info.artist).foregroundStyle(.ink(0.82))
                    Text(verbatim: "·").foregroundStyle(.ink(0.4))
                    Text(info.album).foregroundStyle(.ink(0.55))
                }
            }
            if !info.artist.isEmpty {
                Text(info.artist).foregroundStyle(.ink(0.82))
            } else if showsAlbum, !info.album.isEmpty {
                Text(info.album).foregroundStyle(.ink(0.55))
            }
        }
        .font(.subheadline)
    }

    /// A click on the song goes to the app that plays it, which is what one reaches for to change what is on.
    @ViewBuilder private func link(
        _ info: NowPlayingInfo, @ViewBuilder _ label: () -> some View
    ) -> some View {
        let name =
            info.artist.isEmpty
            ? info.title : info.isNamed ? "\(info.title) by \(info.artist)" : "\(info.title). \(info.artist)"
        if let player = info.player {
            Button {
                NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).first?
                    .activate()
            } label: {
                label()
            }
            .buttonStyle(.plain)
            // The whole name, which may be cut off in the pod.
            .help("\(name)\nShow in \(player.name)")
            .accessibilityLabel("\(name) in \(player.name)")
            .accessibilityHint("Brings \(player.name) to the front")
        } else {
            #if PLAYER_INTEGRATION
            let tooltip = info.page == nil ? name : String(localized: "\(name)\nShow in Apple Music")
            SongPageButton(info: info) { spoken(label(), name).help(tooltip) }
            #else
            spoken(label(), name).help(name)
            #endif
        }
    }

    private func spoken(_ label: some View, _ name: String) -> some View {
        label.accessibilityElement(children: .ignore).accessibilityLabel(name)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// The line that a `SongTimeline` is drawn as.
struct SongTimelineView: View {
    static let height: CGFloat = 20
    /// This close to a mark, a click means the mark.
    private static let reach: CGFloat = 7
    private static let gap: CGFloat = 8

    let timeline: SongTimeline
    let position: Double
    let canJump: Bool
    @Binding var target: SongTimeline.Target?
    let jump: (Double) -> Void
    /// A step from where the music is now. `position` is where it was when this was drawn last, and while the pods are
    /// away nothing is drawn. Says whether there was anywhere to go.
    let go: (SongTimeline.Step) -> Bool
    @State private var width: CGFloat = 1

    /// How wide the time is that no song of this length exceeds. The rest is for the line.
    static func timeWidth(length: Double) -> CGFloat { length < 600 ? 24 : length < 3_600 ? 31 : 40 }
    /// How long the line is in so much room. It begins at its leading edge.
    static func lineWidth(in width: CGFloat, length: Double) -> CGFloat {
        width - gap - timeWidth(length: length)
    }

    var body: some View {
        HStack(spacing: Self.gap) {
            line
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    width = max($0, 1)
                }
                .contentShape(.rect)
                .gesture(click, isEnabled: canJump)
                // Like every button. The first click while another app is in front would only bring this one forward
                // otherwise.
                .allowsWindowActivationEvents(true)
                .onContinuousHover { phase in
                    if canJump, case .active(let point) = phase {
                        target = target(at: point.x)
                    } else {
                        target = nil
                    }
                }
            // Where the music is, also while the pointer is on the line. The title says where a click would go.
            Text(verbatim: SongTimeline.time(position))
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.ink(0.72))
                .fixedSize()
                .frame(width: Self.timeWidth(length: timeline.length), alignment: .trailing)
        }
        .modifier(
            SpokenTimeline(timeline: timeline, position: position, canJump: canJump, jump: jump, go: go))
    }

    private var line: some View {
        Canvas { context, size in
            let middle = size.height / 2
            func bar(_ width: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: 0, y: middle - 1.5, width: width, height: 3), cornerRadius: 1.5)
            }
            let played = size.width * timeline.fraction(of: position)
            context.fill(bar(size.width), with: .style(.ink(0.28)))
            context.fill(bar(played), with: .style(.ink(0.95)))
            for mark in timeline.marks {
                let isMeant = target?.mark == mark
                // The first and the last would be cut off at the ends.
                let half: CGFloat = mark.kind == .drop ? 4 : 1
                let x = min(max(size.width * timeline.fraction(of: mark.position), half), size.width - half)
                switch mark.kind {
                case .section:
                    let height: CGFloat = isMeant ? 14 : 9
                    let tick = CGRect(x: x - 0.75, y: middle - height / 2, width: 1.5, height: height)
                    context.fill(
                        Path(roundedRect: tick, cornerRadius: 0.75), with: .style(.ink(isMeant ? 1 : 0.6)))
                case .drop:
                    let radius: CGFloat = isMeant ? 5.5 : 4
                    let dot = CGRect(x: x - radius, y: middle - radius, width: 2 * radius, height: 2 * radius)
                    // Cut out of the line, so that it is a dot on the bright part too.
                    context.blendMode = .clear
                    context.fill(Path(ellipseIn: dot.insetBy(dx: -1.5, dy: -1.5)), with: .color(.black))
                    context.blendMode = .normal
                    context.fill(Path(ellipseIn: dot), with: .style(.ink(1)))
                }
            }
            let head = CGRect(
                x: min(max(played, 1.25), size.width - 1.25) - 1.25, y: middle - 6.5, width: 2.5, height: 13)
            context.fill(Path(roundedRect: head, cornerRadius: 1.25), with: .style(.ink(1)))
        }
    }

    private func target(at x: CGFloat) -> SongTimeline.Target {
        timeline.target(at: x / width, reach: Self.reach / width)
    }

    /// It goes where the button is let go, so that somebody can look for a place first. A Player would be sent to
    /// every point on the way otherwise.
    private var click: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { target = target(at: $0.location.x) }
            .onEnded {
                jump(target(at: $0.location.x).position)
                // The name of the song again, until the pointer moves on.
                target = nil
            }
    }
}

extension EnvironmentValues {
    /// How the timeline gets the keys: like a button, which with macOS's keyboard navigation is by Tab. The tests can't
    /// turn that on, so there it gets them like a text field.
    @Entry var timelineFocus: FocusInteractions = .activate
}

/// The timeline for the keys and for VoiceOver, for which it is a slider that goes from mark to mark and has every mark
/// as an action as well. With Shift the arrow keys go to what is between two marks. With a Player that isn't connected it
/// only says where the music is.
private struct SpokenTimeline: ViewModifier {
    let timeline: SongTimeline
    let position: Double
    let canJump: Bool
    let jump: (Double) -> Void
    let go: (SongTimeline.Step) -> Bool
    @Environment(\.timelineFocus) private var focus

    func body(content: Content) -> some View {
        content
            .focusable(canJump, interactions: focus)
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat], action: press)
            .accessibilityRepresentation {
                // A slider steps by a tenth of its range, which is no place in a song. So only the direction counts.
                Slider(
                    value: Binding(get: { position }, set: { _ = go($0 > position ? .next : .previous) }),
                    in: 0...timeline.length
                ) {
                    Text("Timeline")
                }
                .accessibilityValue(Text(timeline.value(at: position)))
                .accessibilityActions {
                    if canJump {
                        // They are read from the last to the first.
                        ForEach(timeline.marks.reversed()) { mark in
                            Button {
                                jump(mark.position)
                            } label: {
                                Text(SongTimeline.action(for: mark))
                            }
                        }
                    }
                }
                .disabled(!canJump)
            }
    }

    private func press(_ press: KeyPress) -> KeyPress.Result {
        // Those belong to the menu bar.
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        // Whoever holds the key down would send the music somewhere else thirty times a second.
        guard press.phase == .down else { return .handled }
        let isRight = press.key == .rightArrow
        return go(press.modifiers.contains(.shift) ? isRight ? .forward : .back : isRight ? .next : .previous)
            ? .handled : .ignored
    }
}
