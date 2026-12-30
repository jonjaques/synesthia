import AVFAudio
import CoreAudio
import QuartzCore
import SwiftUI

/// How long sound takes to the ear and a picture to the glass, on one output device.
nonisolated struct EarFound: Codable, Sendable, Identifiable {
    var id = UUID()
    var device: OutputDevice
    /// What the slider said each time that flash and click fell together, in seconds.
    var tries: [Double]
    /// From drawing a frame until it is on the screen, as Metal reports it, in seconds.
    var glass: Double?
    /// How long before the moment a click is meant for the tap's own stamp says that it came, in
    /// seconds. Whoever goes by the tap has that much more to wait for the ear.
    var stampedEarly: Double?

    var ear: Double { tries.median ?? 0 }
}

/// A flash and a click once a second.
///
/// The flash can only come with a refresh of the display, so that is what is planned
/// first, seconds ahead. The click is then meant for the moment of the flash minus what
/// the slider says. That way the refreshes don't blur the result.
nonisolated struct FlashPlan {
    /// When flashes are to be seen, and how many of them have their click already.
    private var flashes: [CFTimeInterval] = []
    private var clicked = 0
    private var previous: CFTimeInterval?
    /// Frames that the flash still lasts.
    private var lit = 0

    /// For the frame that is on the screen at `shown`: whether it is lit, and which clicks have to
    /// be handed over now. `way` is how long sound is assumed to take, and can be negative on a
    /// display that is slower than the speakers.
    mutating func frame(
        shown: CFTimeInterval, now: CFTimeInterval, way: Double
    ) -> (isLit: Bool, clicks: [CFTimeInterval]) {
        defer { previous = shown }
        guard let previous, shown > previous else { return (false, []) }
        // After a pause the time since the last frame says nothing about the display.
        let refresh = shown - previous < 0.05 ? shown - previous : 1.0 / 60
        while (flashes.last ?? 0) < shown + max(way, 0) + 2 {
            let last = flashes.last.map { max($0, shown) } ?? shown
            // A second later, but on a refresh.
            flashes.append(last + (1 / refresh).rounded() * refresh)
        }
        var clicks: [CFTimeInterval] = []
        while clicked < flashes.count, flashes[clicked] - way < now + 0.5 {
            // Right after a move of the slider it can be too late for one.
            if flashes[clicked] - way > now + 0.02 { clicks.append(flashes[clicked] - way) }
            clicked += 1
        }
        if let next = flashes.first, shown > next - refresh / 2 {
            flashes.removeFirst()
            clicked = max(clicked - 1, 0)
            // One that was missed altogether isn't made up for.
            if shown < next + refresh { lit = 4 }
        }
        defer { lit = max(lit - 1, 0) }
        return (lit > 0, clicks)
    }
}

@Observable
final class EarProbe: NSObject, @MainActor CAMetalDisplayLinkDelegate {
    private(set) var isRunning = false
    private(set) var device: OutputDevice?
    private(set) var name = ""
    /// How long the sound is assumed to take, in seconds.
    var way = 0.0
    private(set) var tries: [Double] = []
    private(set) var glass: Double?
    private(set) var stampedEarly: Double?
    private(set) var isAskingTheTap = false
    private(set) var failure: String?

    let layer = CAMetalLayer()
    private var link: CAMetalDisplayLink?
    private var commands: (any MTLCommandQueue)?
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var click: AVAudioPCMBuffer?
    private var plan = FlashPlan()
    /// The moments that the last clicks were meant for, in host time.
    private var meant: [CFTimeInterval] = []
    private var glassTimes: [Double] = []
    private var change: (any NSObjectProtocol)?

    /// Bluetooth takes a few hundred milliseconds and AirPlay up to two seconds. Under zero the
    /// picture is the later one, as on a slow display.
    var range: ClosedRange<Double> { -0.1...(device?.transport == "AirPlay" ? 3 : 0.6) }

    func move(by seconds: Double) {
        way = min(max(way + seconds, range.lowerBound), range.upperBound)
    }

    func look() {
        device = OutputDevice.current()
        name = OutputDevice.currentName() ?? ""
    }

    /// `probes.sh check` runs without the sound.
    func start(isSilent: Bool = false) {
        guard !isRunning else { return }
        look()
        failure = nil
        (tries, glass, glassTimes, stampedEarly) = ([], nil, [], nil)
        (plan, meant) = (FlashPlan(), [])
        way = device?.wayToTheEar ?? 0
        guard let metal = MTLCreateSystemDefaultDevice() else { return }
        layer.device = metal
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        if layer.drawableSize.width < 1 { layer.drawableSize = CGSize(width: 64, height: 64) }
        commands = metal.makeCommandQueue()

        engine.attach(player)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let samples = (0..<960).map { n in
            let time = Double(n) / 48_000
            return Float(0.7 * sin(2 * .pi * 1500 * time) * exp(-300 * time))
        }
        click = Sound.buffer(samples[...], rate: 48_000)
        engine.mainMixerNode.outputVolume = isSilent ? 0 : 1
        do {
            try engine.connectNode(player, to: engine.mainMixerNode, format: format)
            try engine.start()
            try player.playAudio()
        } catch {
            failure = "The sound didn't start. \(error.localizedDescription)"
            return
        }
        isRunning = true
        // Other headphones are another device, so the tries start over.
        change = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
                self?.start(isSilent: isSilent)
            }
        }

        let link = CAMetalDisplayLink(metalLayer: layer)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.delegate = self
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        link?.invalidate()
        link = nil
        if let change { NotificationCenter.default.removeObserver(change) }
        change = nil
        player.stop()
        engine.stop()
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        guard isRunning else { return }
        let frame = plan.frame(shown: update.targetPresentationTimestamp, now: CACurrentMediaTime(), way: way)
        for at in frame.clicks {
            guard let click else { break }
            player.scheduleBuffer(
                click, at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: at)), options: [])
            meant = meant.suffix(19) + [at]
        }
        draw(update.drawable, isLit: frame.isLit)
    }

    private func draw(_ drawable: any CAMetalDrawable, isLit: Bool) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let light = isLit ? 1.0 : 0.05
        pass.colorAttachments[0].clearColor = MTLClearColor(red: light, green: light, blue: light, alpha: 1)
        guard let buffer = commands?.makeCommandBuffer(),
            let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.endEncoding()
        if glassTimes.count < 60 { time(drawable) }
        buffer.present(drawable)
        buffer.commit()
    }

    private func time(_ drawable: any CAMetalDrawable) {
        let drawn = CACurrentMediaTime()
        drawable.addPresentedHandler(
            Self.presented { [weak self] shown in
                Task { @MainActor in
                    guard let self, shown > drawn, self.glassTimes.count < 60 else { return }
                    self.glassTimes.append(shown - drawn)
                    if self.glassTimes.count == 60 { self.glass = self.glassTimes.median }
                }
            })
    }

    /// Metal calls this on a thread of its own, so it can't be a closure of the main actor.
    private nonisolated static func presented(
        _ handler: @escaping @Sendable (CFTimeInterval) -> Void
    ) -> @Sendable (any MTLDrawable) -> Void {
        { handler($0.presentedTime) }
    }

    /// Listens to this app's own clicks through a tap and compares its stamps with the moments they
    /// were meant for. The ear can't tell that apart from the way to it.
    func askTheTap() async {
        guard isRunning, !isAskingTheTap else { return }
        isAskingTheTap = true
        defer { isAskingTheTap = false }
        let heard = await DispatchQueue.global().run { () -> Result<[CFTimeInterval], Tap.Failure> in
            Result { () throws(Tap.Failure) in
                let tap = try Tap(.apps([Bundle.main.bundleIdentifier ?? ""]), keeping: 6)
                let end = ContinuousClock.now + .seconds(10)
                while !tap.recorder.isFull, .now < end { Thread.sleep(forTimeInterval: 0.1) }
                tap.close()
                return tap.recorder.clicks
            }
        }
        switch heard {
        case .failure(let error): failure = error.reason
        case .success(let heard):
            // Two clicks are a second apart, so the nearest is the right one.
            stampedEarly =
                heard.compactMap { stamp in
                    meant.map { $0 - stamp }.min { abs($0) < abs($1) }
                }.median
            failure = stampedEarly == nil ? "The tap heard no click. Has macOS allowed it?" : nil
        }
    }

    /// Notes where the slider is, and moves it away, so that the next try starts afresh.
    func together(in notebook: Notebook) {
        tries.append(way.tidy)
        if tries.count == 3, let device {
            notebook.findings.ear.append(
                EarFound(
                    device: device, tries: tries, glass: glass?.tidy, stampedEarly: stampedEarly?.tidy))
            stop()
        } else {
            move(by: Double.random(in: 0.06...0.14) * (Bool.random() ? 1 : -1))
        }
    }
}

private struct FlashView: NSViewRepresentable {
    let layer: CAMetalLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = layer
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct EarPage: View {
    @Environment(Notebook.self) private var notebook
    let probe: EarProbe

    var body: some View {
        @Bindable var probe = probe
        Page(
            title: "Ear",
            question: "Is what Core Audio reports about the speakers true?",
            steps: [
                "Choose the speakers or headphones in Control Center, turn it up a little and press Start.",
                "Move the slider until flash and click fall together. The arrow keys move it by 5 ms. Under 0 the display is the slower one.",
                "Press Ask the Tap once. It needs the permission from the Tap probe, and takes six seconds.",
                "Press \"They Fall Together\". The slider jumps away, and you do it again, three times in all.",
                "Do this on the Mac's speakers, with Bluetooth headphones and over AirPlay.",
            ]
        ) {
            FlashView(layer: probe.layer)
                .frame(height: 120)
                .clipShape(.rect(cornerRadius: 8))
            HStack {
                Button(probe.isRunning ? "Stop" : "Start") {
                    if probe.isRunning { probe.stop() } else { probe.start() }
                }
                .buttonStyle(.borderedProminent)
                Slider(value: $probe.way, in: probe.range) { Text("The sound takes") }
                    .disabled(!probe.isRunning)
                Text(probe.way.inMilliseconds).monospacedDigit().frame(width: 80, alignment: .trailing)
                Button("5 Less") { probe.move(by: -0.005) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("5 More") { probe.move(by: 0.005) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            HStack {
                Button("They Fall Together (\(probe.tries.count) of 3)") { probe.together(in: notebook) }
                Button("Ask the Tap") { Task { await probe.askTheTap() } }
                    .disabled(probe.isAskingTheTap)
                if probe.isAskingTheTap { ProgressView().controlSize(.small) }
            }
            .disabled(!probe.isRunning)
            if let failure = probe.failure { Text(failure).foregroundStyle(.red) }
            if let device = probe.device {
                LabeledContent("Now playing on \(probe.name), \(device.transport)") {
                    Text(Self.report(device))
                }
            }
            if let glass = probe.glass {
                LabeledContent("From drawing a frame to seeing it") { Text(glass.inMilliseconds) }
            }
            if let early = probe.stampedEarly {
                LabeledContent("The tap's stamp on a click, before the moment it is meant for") {
                    Text(early.inMilliseconds)
                }
            }
        } found: {
            if notebook.findings.ear.isEmpty { Text("Nothing by ear yet.") }
            ForEach(notebook.findings.ear) { found in
                LabeledContent {
                    Text(found.tries.map(\.inMilliseconds).joined(separator: ", "))
                    Button("Remove", systemImage: "trash") {
                        notebook.findings.ear.removeAll { $0.id == found.id }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                } label: {
                    Text(
                        "\(found.device.transport): \(found.ear.inMilliseconds) by ear, \(found.device.wayToTheEar.inMilliseconds) reported"
                    )
                }
            }
            LabeledContent("What Core Audio reports for every output") {
                Text(
                    notebook.findings.outputs.map { "\($0.transport): \(Self.report($0))" }
                        .joined(separator: "\n"))
            }
        }
        .onAppear { probe.look() }
        .onDisappear { probe.stop() }
    }

    static func report(_ device: OutputDevice) -> String {
        "\(device.wayToTheEar.inMilliseconds) to the ear (\(device.wholeWay.inMilliseconds) with safety offset and buffer)"
    }
}
