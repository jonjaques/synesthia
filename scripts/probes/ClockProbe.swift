import AVFAudio
import MusicUnderstanding
import SwiftUI

/// What the clock is judged by. `probes.sh score` hands `readings` and `beats` to
/// score.py, which knows the limits.
nonisolated struct SongFound: Codable, Sendable, Identifiable {
    var id = UUID()
    /// "tap", or the name of a test song.
    var source: String
    /// The tempo somebody looked up, and the one that was found.
    var tempo: Double
    var foundTempo: Double
    var seconds: Double
    /// Samples the tap lost.
    var missing: Int
    /// The true beats, in seconds from the start of the recording.
    var beats: [Double]
    var quarters: [Double]
    var offBeat: Double
    var isAtTheEdge: Bool
    var readings: [Reading]
    /// The median, in milliseconds.
    var readingTook: Double
    /// Whether somebody heard the clicks on the beat. Until then the song says nothing.
    var clicksAreRight: Bool?
}

/// What Music Understanding says about the last 16 seconds.
nonisolated struct Reading: Codable, Sendable {
    var start: Double
    var end: Double
    var beats: [Double] = []
    var bars: [Double] = []
}

/// A recording in memory, in one channel.
nonisolated struct Sound: Sendable {
    var samples: [Float]
    var rate: Double
    var seconds: Double { Double(samples.count) / rate }

    /// One of the songs that probes.sh puts into the app.
    init?(testSong name: String) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "m4a"),
            let file = try? AVAudioFile(forReading: url),
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
            (try? file.read(into: buffer)) != nil, let channels = buffer.floatChannelData
        else { return nil }
        let count = Int(buffer.format.channelCount)
        samples = (0..<Int(buffer.frameLength)).map { frame in
            (0..<count).reduce(Float(0)) { $0 + channels[$1][frame] } / Float(count)
        }
        rate = file.processingFormat.sampleRate
    }

    init(samples: [Float], rate: Double) {
        self.samples = samples
        self.rate = rate
    }

    static func buffer(_ samples: ArraySlice<Float>, rate: Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer {
            buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count)
        }
        return buffer
    }

    /// As the app would keep it, at 16,000 samples a second.
    func forListening() -> Sound? {
        let whole = Self.buffer(samples[...], rate: rate)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        guard let converter = AVAudioConverter(from: whole.format, to: format),
            let result = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 16_000) + 1024)
        else { return nil }
        nonisolated(unsafe) var left: AVAudioPCMBuffer? = whole
        var error: NSError?
        converter.convert(to: result, error: &error) { _, status in
            defer { left = nil }
            status.pointee = left == nil ? .endOfStream : .haveData
            return left
        }
        guard error == nil else { return nil }
        let samples = UnsafeBufferPointer(start: result.floatChannelData![0], count: Int(result.frameLength))
        return Sound(samples: Array(samples), rate: 16_000)
    }

    /// A Reading of the last 16 seconds for every second from the fourth on. That is what
    /// `analyze <song> 16 1` writes, and what score.py expects.
    @concurrent func readings(
        progress: @Sendable (Double) -> Void
    ) async -> (all: [Reading], took: Double) {
        guard let sound = forListening() else { return ([], 0) }
        var readings: [Reading] = []
        var took: [Double] = []
        for end in stride(from: 4, through: sound.seconds, by: 1) {
            guard !Task.isCancelled else { break }
            let start = max(0, end - 16)
            let part = sound.samples[Int(start * 16_000)..<Int(end * 16_000)]
            let buffer = AVReadOnlyAudioPCMBuffer(copying: Self.buffer(part, rate: 16_000))
            let provider = AsyncStream<AVReadOnlyAudioPCMBuffer> {
                $0.yield(buffer)
                $0.finish()
            }
            var reading = Reading(start: start, end: end)
            let began = ContinuousClock.now
            // The app asks for the instruments along with it.
            if let rhythm = try? await MusicUnderstandingSession(audioProvider: provider)
                .analyze(for: [.rhythm, .instrumentActivity]).rhythm
            {
                reading.beats = rhythm.beats.map { ($0.seconds + start).tidy }
                reading.bars = rhythm.bars.map { ($0.seconds + start).tidy }
            }
            took.append((ContinuousClock.now - began) / .milliseconds(1))
            readings.append(reading)
            progress(end / sound.seconds)
        }
        return (readings, took.median ?? 0)
    }

    /// Ten seconds from `start` on, with a click on every beat.
    func withClicks(on beats: [Double], from start: Double) -> AVAudioPCMBuffer {
        let first = Int(start * rate)
        var part = Array(samples[first..<min(first + Int(10 * rate), samples.count)])
        let loudest = part.map(abs).max() ?? 0
        if loudest > 0 { part = part.map { $0 / loudest * 0.5 } }
        for beat in beats {
            let at = Int(((beat - start) * rate).rounded())
            for n in 0..<Int(0.03 * rate) where part.indices.contains(at + n) {
                let time = Double(n) / rate
                part[at + n] += Float(0.45 * sin(2 * .pi * 1800 * time) * exp(-160 * time))
            }
        }
        return Self.buffer(part[...], rate: rate)
    }
}

@Observable
final class ClockProbe {
    enum Stage: Equatable {
        case ready
        case asking
        case listening(seconds: Double, level: Float)
        case thinking(Double)
        case clicks
        case failed(String)
    }
    private(set) var stage = Stage.ready
    /// As it is typed. A field for a number would only hand it over after Return.
    var typed = ""
    var tempo: Double? { Double(typed.replacing(",", with: ".")).flatMap { $0 >= 40 ? $0 : nil } }
    /// The song whose clicks are to be judged. Its sound goes with the answer.
    private(set) var song: SongFound?
    private var sound: Sound?
    private var clicksFrom = 0.0

    private nonisolated static let length = 90.0
    private static let queue = DispatchQueue(label: "probes.clock.tap")
    private var work: Task<Void, Never>?
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()

    var isBusy: Bool {
        switch stage {
        case .ready, .clicks, .failed: false
        case .asking, .listening, .thinking: true
        }
    }

    func listen() {
        guard !isBusy, let tempo else { return }
        forget()
        stage = .asking
        work = Task {
            let opened = await Self.queue.run {
                Result { () throws(Tap.Failure) in try Tap(.everything, keeping: Self.length) }
            }
            switch opened {
            case .failure(let failure):
                stage = .failed(failure.reason)
            case .success(let tap):
                let began = ContinuousClock.now
                while !tap.recorder.isFull, !Task.isCancelled {
                    stage = .listening(seconds: tap.recorder.seconds, level: tap.recorder.takePeak())
                    // Without the permission it goes on delivering zeros for ever, and when
                    // nobody has answered the question, nothing at all.
                    if tap.recorder.silence == nil, began.duration(to: .now) > .seconds(8) { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                await Self.queue.run { tap.close() }
                guard !Task.isCancelled else { return }
                guard tap.recorder.isFull else {
                    stage = .failed(
                        """
                        Nothing but silence. Either nothing plays, or macOS doesn't allow it: \
                        \(Tap.permission). The permission counts from the next try on.
                        """)
                    return
                }
                await findBeats(
                    in: Sound(samples: tap.recorder.samples, rate: Recorder.rate), source: "tap",
                    tempo: tempo,
                    missing: tap.recorder.missingSamples)
            }
        }
    }

    func tryTestSong() {
        guard !isBusy else { return }
        forget()
        stage = .thinking(0)
        work = Task {
            guard let sound = Sound(testSong: "house") else {
                stage = .failed("The test song isn't in the app. probes.sh needs uv to write it.")
                return
            }
            await findBeats(in: sound, source: "house", tempo: 128, missing: 0)
        }
    }

    private func findBeats(in sound: Sound, source: String, tempo: Double, missing: Int) async {
        stage = .thinking(0)
        let found = await Self.study(sound, source: source, tempo: tempo, missing: missing) { part in
            Task { @MainActor [weak self] in
                if case .thinking = self?.stage { self?.stage = .thinking(part) }
            }
        }
        guard !Task.isCancelled else { return }
        guard let found else {
            stage = .failed("There is no beat to be found in this sound.")
            return
        }
        self.sound = sound
        song = found
        clicksFrom = min(30, max(0, sound.seconds - 10))
        stage = .clicks
    }

    @concurrent nonisolated static func study(
        _ sound: Sound, source: String, tempo: Double, missing: Int,
        progress: @Sendable (Double) -> Void
    ) async -> SongFound? {
        guard let steady = Steady(samples: sound.samples, rate: sound.rate, about: tempo) else { return nil }
        let (readings, took) = await sound.readings(progress: progress)
        return SongFound(
            source: source, tempo: tempo, foundTempo: steady.bpm, seconds: sound.seconds.tidy,
            missing: missing, beats: steady.beats(until: sound.seconds).map(\.tidy),
            quarters: steady.quarters.map(\.tidy), offBeat: steady.offBeat.tidy,
            isAtTheEdge: steady.isAtTheEdge, readings: readings, readingTook: took)
    }

    /// Ten seconds of the song with a click on each beat, and another ten the next time.
    func playClicks() {
        guard let sound, let song else { return }
        let part = sound.withClicks(on: song.beats, from: clicksFrom)
        clicksFrom += 20
        if clicksFrom + 10 > sound.seconds { clicksFrom = 0 }
        player.stop()
        do {
            if !engine.isRunning {
                engine.attach(player)
                try engine.connectNode(player, to: engine.mainMixerNode, format: part.format)
                try engine.start()
            }
            player.scheduleBuffer(part, at: nil)
            try player.playAudio()
        } catch { stage = .failed("The clicks didn't play. \(error.localizedDescription)") }
    }

    func judge(clicksAreRight: Bool, in notebook: Notebook) {
        guard var song else { return }
        song.clicksAreRight = clicksAreRight
        notebook.findings.clock.append(song)
        forget()
        stage = .ready
        typed = ""
    }

    func cancel() {
        work?.cancel()
        forget()
        stage = .ready
    }

    private func forget() {
        player.stop()
        engine.stop()
        (sound, song) = (nil, nil)
    }
}

struct ClockPage: View {
    @Environment(Notebook.self) private var notebook
    let probe: ClockProbe

    private var songs: [SongFound] { notebook.findings.clock.filter { $0.source == "tap" } }

    var body: some View {
        @Bindable var probe = probe
        Page(
            title: "Clock",
            question: "Does the Beat Clock find the beat in songs that people listen to?",
            steps: [
                "Pick a released song with a steady beat, look up its tempo and type it in. Some lists give half or double the tempo.",
                "Play it in Spotify or Music, let the beat come in, and press Listen. For 90 seconds nothing else may make a sound.",
                "Pause the Player and wait about 20 seconds. The first time takes 20 more.",
                "Play the clicks and say whether they are on every beat. If they leave out every second one, the list gave half the tempo. Press Off, type the double and listen again. If they are off in another way, the song says nothing about the clock, and another takes its place.",
                "After ten songs press Copy Results and run: make probes ARGS=score",
            ]
        ) {
            HStack {
                TextField("Tempo", text: $probe.typed, prompt: Text("128"))
                    .labelsHidden().frame(width: 80)
                Text("BPM")
                Button("Listen") { probe.listen() }
                    .buttonStyle(.borderedProminent)
                    .disabled(probe.isBusy || probe.tempo == nil)
                Button("Try It with a Test Song") { probe.tryTestSong() }.disabled(probe.isBusy)
                Spacer()
                if probe.isBusy { Button("Stop") { probe.cancel() } }
            }
            switch probe.stage {
            case .ready: EmptyView()
            case .asking: Text("Opening the tap. macOS may be asking whether it is allowed.")
            case .listening(let seconds, let level):
                ProgressView(value: min(seconds, 90), total: 90) {
                    Text("Listening, \(Int(90 - min(seconds, 90))) s to go")
                }
                Meter(level: level)
            case .thinking(let part):
                ProgressView(value: part) { Text("Asking Music Understanding, as the app would") }
            case .clicks:
                if let song = probe.song {
                    Text(
                        "Found \(song.foundTempo, specifier: "%.2f") BPM. Are the clicks on every beat?")
                    if song.isAtTheEdge {
                        Text("That is at the edge of what was looked at, so the tempo is probably wrong.")
                            .foregroundStyle(.orange)
                    }
                    HStack {
                        Button("Play Ten Seconds with Clicks") { probe.playClicks() }
                            .buttonStyle(.borderedProminent)
                        Button("On Every Beat") { probe.judge(clicksAreRight: true, in: notebook) }
                        Button("Off") { probe.judge(clicksAreRight: false, in: notebook) }
                    }
                }
            case .failed(let why): Text(why).foregroundStyle(.red)
            }
        } found: {
            let good = songs.filter { $0.clicksAreRight == true }.count
            Text(
                songs.isEmpty
                    ? "No song yet."
                    : "\(good) of 10 songs with their clicks on every beat. score.py says how the clock did on them."
            )
            ForEach(Array(notebook.findings.clock.enumerated()), id: \.element.id) { number, song in
                LabeledContent {
                    Text(song.clicksAreRight == true ? "counts" : "clicks off")
                    Button("Remove", systemImage: "trash") {
                        notebook.findings.clock.removeAll { $0.id == song.id }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                } label: {
                    Text(
                        "\(number + 1). \(song.foundTempo, specifier: "%.2f") BPM\(song.source == "tap" ? "" : ", a test song")"
                    )
                    Text(
                        "\(song.readings.count) Readings, \(song.readingTook, specifier: "%.0f") ms each. \(song.missing) samples lost."
                    )
                }
            }
        }
    }
}
