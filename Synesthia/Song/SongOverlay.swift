#if DEBUG
import QuartzCore
import SwiftUI

/// Counts the refreshes of the display that went by without a new picture. Working out a Reading keeps the Mac busy
/// for an eighth of a second, and that must not cost any.
nonisolated struct RefreshLog {
    private(set) var lost = 0
    /// Of those, how many went by between two pictures while a Reading was being made at some time.
    private(set) var lostToReadings = 0
    /// How many seconds have been watched.
    private(set) var watched = 0.0
    private var last: Double?
    private var before = SongListener.State()

    /// A picture is drawn at the host time `time`, and one is due every `period`. `state` is what the listener says.
    mutating func note(drawnAt time: Double, every period: Double, state: SongListener.State) {
        defer { (last, before) = (time, state) }
        // After more than a second somebody has had the window covered or minimized.
        guard let last, period > 0, time - last < 1 else { return }
        watched += time - last
        let missing = max(0, Int(((time - last) / period).rounded()) - 1)
        lost += missing
        // One can begin and end between two pictures, if the display stands still for long enough.
        if before.isAsking || state.asked > before.asked { lostToReadings += missing }
    }
}

/// What the app knows about the song, over the canvas: the grid and how sure it is, energy, Builds and Drops, who
/// plays, the Song Map if there is one, the last Readings, how long picture and sound are on their way, and lost
/// refreshes. All of it is about the moment that the last frame was about.
///
/// Debug builds have it in the Debug menu, or start with it: `open "$(make -s app-path)" --args -showsBeatClock
/// YES`. It has a plain background and no glass, because glass takes the GPU's time and this counts frames.
struct SongOverlay: View {
    static let key = "showsBeatClock"

    let songClock: SongClock
    let ear: WayToTheEar
    @AppStorage(SongOverlay.key) private var isShown = false

    var body: some View {
        if isShown {
            // It asks and isn't told, like everything that draws sound.
            TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
                let frame = songClock.frame ?? FrameMoment(time: CACurrentMediaTime())
                SongOverlayPanel(
                    moment: songClock.moment, state: songClock.listener.state(at: frame.known),
                    source: songClock.source, listens: songClock.listens, refreshes: songClock.refreshes,
                    frame: frame, glass: songClock.glass, device: ear.device,
                    ear: ear.seconds(for: songClock.source))
            }
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 40)
            .padding(.leading, 16)
            .onAppear { songClock.refreshes = RefreshLog() }
        }
    }
}

/// The overlay at one moment.
struct SongOverlayPanel: View {
    let moment: SongMoment
    let state: SongListener.State
    let source: AudioSourceKind
    let listens: Bool
    let refreshes: RefreshLog
    let frame: FrameMoment
    let glass: (seconds: Double, isKnown: Bool)
    let device: OutputDevice?
    let ear: Double

    private var now: Double { frame.time }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(headline).bold()
            Text(count)
            grid.frame(height: 36)
            Text(drops)
            levels.frame(height: 24)
            if let known = state.known { Text(place(in: known)) }
            Text(state.isAsking ? "Reading…" : "Readings")
            ForEach(Array(state.answers.reversed().enumerated()), id: \.offset) { _, answer in
                Text(line(answer)).foregroundStyle(answer.verdict == .misses ? .orange : .primary)
            }
            Text(ways)
            Text(lost).foregroundStyle(refreshes.lost > 0 ? .orange : .primary)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(10)
        .frame(width: 440, alignment: .leading)
        .background(.black.opacity(0.7), in: .rect(cornerRadius: 8))
        .environment(\.colorScheme, .dark)
    }

    private var headline: String {
        if !listens { return "\(source.label): not listened to, goes by the Hits" }
        guard moment.hasGrid else { return "\(source.label): no beat yet, goes by the Hits" }
        if let known = state.known {
            return String(
                format: "%@: %.1f BPM by its Song Map, %@", source.label, moment.bpm,
                known.misses > 0 ? "which doesn't fit" : "\(known.fitting) Readings fit")
        }
        return String(
            format: "%@: %.1f BPM, %d of 3 fit, grid %d", source.label, moment.bpm,
            Int((3 * moment.confidence).rounded()), state.clock.grids)
    }

    private var count: String {
        String(
            format: "beat %6.2f  bar %d, %d of %d  section %d, %2.0f%%  strength %.2f", moment.beats,
            moment.bar,
            moment.beatInBar + 1, moment.beatsPerBar, moment.section, 100 * moment.sectionPhase,
            moment.strength)
    }

    private var drops: String {
        func beats(_ count: Double) -> String {
            count < SongMoment.farAway ? String(format: "%.1f beats", count) : "unknown"
        }
        return "last Drop \(beats(moment.sinceDrop)), next \(beats(moment.toDrop))"
    }

    private func place(in song: KnownSong) -> String {
        func clock(_ time: Double) -> String {
            String(
                format: "%d:%04.1f", Int(max(time, 0)) / 60, max(time, 0).truncatingRemainder(dividingBy: 60))
        }
        return "map: \(clock(song.position(at: now))) of \(clock(song.map.length)), "
            + "Section \(song.section(at: now).section + 1) of \(song.map.sections.count)"
    }

    /// Everything that goes from 0 to 1.
    private var levels: some View {
        HStack(spacing: 8) {
            ForEach(
                [
                    ("energy", moment.energy), ("build", moment.build), ("drop", moment.drop),
                    ("voice", moment.vocal), ("drums", moment.drum), ("bass", moment.bassLine),
                    ("other", moment.other),
                ], id: \.0
            ) { name, value in
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                    Rectangle().fill(.white.opacity(0.15))
                        .overlay(alignment: .leading) {
                            GeometryReader { place in
                                Rectangle().fill(.orange).frame(
                                    width: place.size.width * min(max(value, 0), 1))
                            }
                        }
                        .frame(height: 4)
                }
            }
        }
    }

    /// How long a picture and a sound take from now, what the device says about the second, and what comes of it.
    private var ways: String {
        func ms(_ seconds: Double) -> String { String(format: "%.0f ms", 1_000 * seconds) }
        let off = frame.time - frame.now
        var lines = [
            "glass \(ms(glass.seconds))\(glass.isKnown ? "" : ", a guess"), ear \(ms(ear)): "
                + "draws what was heard \(ms(abs(off))) \(off < 0 ? "ago" : "from now")"
        ]
        if frame.standing > 0 { lines.append("waits for the sound, \(ms(frame.standing)) so far") }
        if let device {
            lines.append(
                "\(device.name): \(device.latency) + \(device.streamLatency) frames at \(Int(device.rate)) Hz"
            )
        }
        return lines.joined(separator: "\n")
    }

    private var lost: String {
        String(
            format: "%d refreshes lost in %d:%02d, %d of them to a Reading", refreshes.lost,
            Int(refreshes.watched) / 60, Int(refreshes.watched) % 60, refreshes.lostToReadings)
    }

    private func line(_ answer: SongListener.Answer) -> String {
        let verdict =
            switch answer.verdict {
            case .fits: "fits"
            case .startsGrid: "starts a grid"
            case .misses: "misses"
            }
        let tempo = answer.period.map { String(format: "%.1f BPM", 60 / $0) } ?? "no beat"
        return String(
            format: "%4.0f s ago, %2d beats in %.2f s: %@, %@%@", now - answer.end, answer.beats, answer.took,
            verdict, tempo, answer.map == .misses ? ", not in the map" : "")
    }

    /// Two seconds before now and two after. A line for every beat of the clock or the map, a tall one where a bar begins, and
    /// in the middle a bar that a Pulse fills.
    private var grid: some View {
        Canvas { [now] context, size in
            func x(_ time: Double) -> Double { size.width * (0.5 + (time - now) / 4) }
            let grid = state.grid
            if let period = grid.period(at: now), let place = grid.beat(at: now) {
                for beat in Int((place - 2 / period).rounded(.up))...Int((place + 2 / period).rounded(.down))
                {
                    guard let time = grid.when(Double(beat), near: now) else { continue }
                    let height = grid.beginsBar(beat) ? size.height : size.height / 2
                    context.fill(
                        Path(CGRect(x: x(time) - 1, y: size.height - height, width: 2, height: height)),
                        with: .color(.white.opacity(time < now ? 0.35 : 0.9)))
                }
            }
            let pulse = size.height * moment.pulse
            context.fill(
                Path(CGRect(x: size.width / 2 - 4, y: size.height - pulse, width: 8, height: pulse)),
                with: .color(.orange))
            context.fill(
                Path(CGRect(x: size.width / 2 - 0.5, y: 0, width: 1, height: size.height)),
                with: .color(.orange))
        }
    }
}

/// The overlay's menu item.
struct SongOverlayToggle: View {
    @AppStorage(SongOverlay.key) private var isShown = false

    var body: some View { Toggle("Show Beat Clock", isOn: $isShown) }
}
#endif
