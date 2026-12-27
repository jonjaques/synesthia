import MetalKit
import QuartzCore
import SwiftUI

/// The process-wide Metal objects every visualizer needs.
///
/// Built once, lazily, and **optional on purpose**: `MTLCreateSystemDefaultDevice()`
/// returns nil on a Mac with no usable Metal device — most plausibly a virtual
/// machine, which is exactly where App Review sometimes runs. Crashing there
/// would be an automatic rejection with no diagnostic attached, so the whole
/// app degrades to an explanatory view instead (see `MetalUnavailableView`).
struct MetalRenderContext {
    let device: MTLDevice
    let queue: MTLCommandQueue
    /// All shader functions, compiled at build time from the `.metal` files next
    /// to this one into the app's default library.
    let library: MTLLibrary

    static let shared: MetalRenderContext? = {
        guard let device = MTLCreateSystemDefaultDevice(),
            let queue = device.makeCommandQueue(),
            let library = device.makeDefaultLibrary()
        else { return nil }
        return MetalRenderContext(device: device, queue: queue, library: library)
    }()
}

/// Hosts an MTKView and forwards each frame to the currently selected visualizer,
/// and now and then to a second one (see `Lineup`).
///
/// `MTKView` is MetalKit's AppKit view that owns the drawable surface and
/// calls its delegate once per display refresh; `NSViewRepresentable` is the
/// SwiftUI bridge that lets it sit inside the SwiftUI hierarchy. The
/// `Coordinator` is the long-lived object behind the value-type view struct —
/// it owns all the Metal machinery and acts as the MTKView's delegate.
///
/// This is the *pull* end of the audio pipeline: nothing pushes audio data at
/// the UI; every frame the coordinator asks what will be heard when the frame is
/// seen (see `CanvasTime`), and hands the answer to the visualizer.
struct MetalVisualizerView: NSViewRepresentable {
    let appState: AppState
    let context: MetalRenderContext

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState, context: context)
    }

    func makeNSView(context: Context) -> MTKView {
        let coordinator = context.coordinator
        let view = MTKView()
        view.device = coordinator.context.device
        view.delegate = coordinator
        view.colorPixelFormat = Coordinator.pixelFormat
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        // Drive continuously from an internal display link rather than on
        // demand — the visuals animate even when SwiftUI has nothing to update.
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        // We never read the framebuffer back; letting Metal know enables
        // memoryless/optimized storage for it.
        view.framebufferOnly = true
        // The coordinator owns the drawable size (see updateDrawableSize):
        // no more pixels than the panel has, fewer when the GPU can't hold
        // the frame rate, and the layer scales the result to fit.
        view.autoResizeDrawable = false
        view.layer?.backgroundColor = .black
        coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {}

    static func dismantleNSView(_ nsView: MTKView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let appState: AppState
        let context: MetalRenderContext

        /// The canvas's format, which visualizers build their last pass for.
        static let pixelFormat = MTLPixelFormat.bgra8Unorm

        /// Command buffers at or past this status are done, well or badly.
        private static let finished = MTLCommandBufferStatus.completed.rawValue

        private weak var view: MTKView?

        /// The visualizers: the one on the canvas, and whichever comes next.
        private lazy var lineup = Lineup(
            find: { VisualizerRegistry.shared.descriptor(id: $0) },
            make: { [workshop] in await workshop.build($0.make, width: $1, height: $2) })
        private var hasWarmedUp = false
        private lazy var workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: Coordinator.pixelFormat)
        private let startTime = CACurrentMediaTime()
        private var lastFrameTime = CACurrentMediaTime()
        /// The last refresh that `pace` let through, whether or not a frame was
        /// drawn for it, and how long that took.
        private var lastRefresh = CACurrentMediaTime()
        private var lastDraw = 0.0

        /// When there was last anything to hear.
        private var lastSound = CACurrentMediaTime()
        private var isWatched = false

        /// Builds each frame's uniforms, and keeps the little state that takes
        /// (last frame's envelopes, the counters, the Reduce Motion smoother, the cover).
        private var composer = FrameComposer()
        /// The music of the last 32 beats, for whichever visualizer wants it. Nothing is drawn
        /// without it.
        private lazy var music = workshop.build(now: MusicTextures.init(device:))

        /// How much of the display's resolution to render at (see
        /// `adaptResolution`).
        private var ladders = RenderScaleLadders()
        /// What they last decided.
        private var renderScale: CGFloat = 1
        /// Keeps frames from queueing up in front of the display.
        private var backlog = FrameBacklog()
        /// Keeps the canvas from drawing more frames than the display takes.
        private var pace = DisplayPace()
        /// Which sound each frame is about.
        private var canvasTime = CanvasTime()
        /// What that number can depend on. It is found out anew when any of it
        /// changes.
        private var paceSetting = (rate: 0, isLowPower: false, size: CGSize.zero)
        /// The frames the GPU hadn't finished when last asked, oldest first.
        private var unfinished: [any MTLCommandBuffer] = []
        private var lastScaleCheck = CACurrentMediaTime()

        /// The panel's pixels per backing pixel (see `PanelPixels`). Asking
        /// means listing every display mode, so it is kept until the window
        /// changes screen or the screens themselves change.
        private var panelScale: CGFloat?

        /// The display MTKView's timer runs on: whichever was the main one
        /// when the view was made. It doesn't follow the window to another.
        private let timerDisplay = CGMainDisplayID()
        private var timerRate: Double?

        init(appState: AppState, context: MetalRenderContext) {
            self.appState = appState
            self.context = context
            super.init()
        }

        /// Wires up the notifications that govern pausing. Frame *rate* is
        /// recomputed inside `draw`, but pausing cannot be: a paused view stops
        /// being drawn, so nothing inside the draw loop could ever un-pause it.
        func attach(to view: MTKView) {
            self.view = view
            let center = NotificationCenter.default
            for name in [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSApplication.didHideNotification,
                NSApplication.didUnhideNotification,
            ] {
                center.addObserver(
                    self, selector: #selector(pacingChanged),
                    name: name, object: nil)
            }
            for name in [
                NSWindow.didChangeScreenNotification,
                NSApplication.didChangeScreenParametersNotification,
            ] {
                center.addObserver(
                    self, selector: #selector(screenChanged),
                    name: name, object: nil)
            }
            // Selector-based observers are removed automatically when the
            // observer deallocates, so there is no deinit to write.
            updatePauseState()
            Task { lineup.crossfader = await workshop.build(CrossfadeRenderer.init) }
        }

        /// The window is gone, and with it whatever there was to watch.
        func detach() {
            view?.isPaused = true
            appState.setCanvas(ObjectIdentifier(self), isVisible: false)
            setWatched(false)
        }

        @objc private func pacingChanged(_ note: Notification) {
            updatePauseState()
        }

        @objc private func screenChanged(_ note: Notification) {
            panelScale = nil
            timerRate = nil
            findOutPace()
            canvasTime.glass.forget()
        }

        /// Another display, another frame rate, or a window that nobody has seen for a while: how many frames there can
        /// be and how long they take has to be found out anew.
        private func findOutPace() {
            pace = DisplayPace()
            canvasTime.glass.startOver()
        }

        /// Stop rendering entirely when no pixel we draw can be seen. Without
        /// this the view renders at full rate behind other windows and in the
        /// Dock — the classic laptop-fan complaint.
        private func updatePauseState() {
            guard let view, view.window != nil else { return }
            let isPaused = !isInView(view)
            if view.isPaused, !isPaused { findOutPace() }
            view.isPaused = isPaused
            appState.setCanvas(ObjectIdentifier(self), isVisible: !isPaused)
            updateWatched(isVisible: !isPaused)
        }

        private func isInView(_ view: MTKView) -> Bool {
            guard let window = view.window else { return false }
            return window.occlusionState.contains(.visible) && !window.isMiniaturized
        }

        /// Tells the app whether the display has to stay on for this canvas.
        private func updateWatched(isVisible: Bool) {
            let silence = CACurrentMediaTime() - lastSound
            setWatched(CanvasPower.keepsDisplayAwake(isVisible: isVisible, silence: silence))
        }

        private func setWatched(_ watched: Bool) {
            guard watched != isWatched else { return }
            isWatched = watched
            appState.setCanvas(ObjectIdentifier(self), isWatched: watched)
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        /// Called by the MTKView once per display refresh. Each frame: take in
        /// the sound that is heard when it is seen, see whether another visualizer is due,
        /// gather music + tuning into a `VizUniforms`, let the current visualizer
        /// encode its drawing (and a second one, see `Lineup`), then present.
        func draw(in view: MTKView) {
            let now = CACurrentMediaTime()
            // A window that opens behind the lock screen isn't visible and never
            // was, and that isn't a change anybody is told about.
            guard isInView(view) else { return updatePauseState() }
            updateFrameRate(view)
            let tick = refreshPeriod(of: view)
            guard pace.takes(tickAt: now, every: tick) else { return }
            let interval = now - lastRefresh
            lastRefresh = now
            defer { lastDraw = CACurrentMediaTime() - now }
            if backlog.takeSkip() { return }

            adaptResolution(view)
            updateDrawableSize(view)
            guard view.drawableSize.width > 0, view.drawableSize.height > 0 else { return }

            // Frame delta, clamped so a hiccup (debugger pause, window drag)
            // doesn't produce one giant simulation step.
            let dt = min(max(now - lastFrameTime, 0), 0.1)
            lastFrameTime = now

            let (snapshot, song) = canvasTime.look(
                at: now, ear: appState.ear, clock: appState.songClock, analyzer: appState.analyzer)
            #if DEBUG
            appState.songClock.refreshes.note(
                drawnAt: now, every: tick * Double(pace.ticks), state: appState.songClock.listener.state)
            #endif
            if CanvasPower.isAudible(snapshot.loudness, from: appState.sourceKind) { lastSound = now }
            updateWatched(isVisible: true)
            composer.advance(
                snapshot: snapshot, moment: song, cover: appState.coverColors(at: now),
                time: Float(now - startTime), dt: Float(dt), reduceMotion: appState.reduceMotion,
                music: music)

            let canvas = FrameTarget(view)
            // Nothing switches under the hand of somebody in the options or in a menu,
            // whose Reset and Palette are about the visualizer on the canvas.
            let isBusy = appState.isTuning || RunLoop.current.currentMode == .eventTracking
            let step = appState.sharedDirector.advance(
                lineup, at: now, by: dt, moment: song,
                canvas: lineup.canvas(
                    selected: appState.visualizerID, isBusy: isBusy, silence: now - lastSound),
                isOn: appState.director.directs(reduceMotion: appState.reduceMotion),
                cast: { appState.director.cast() })
            let successor = lineup.advance(
                appState.visualizerID, at: now, by: dt, width: canvas.width, height: canvas.height,
                isCalm: appState.reduceMotion, hasLostFrame: takeFinishedFrames(), step: step)
            if let successor { appState.directVisualizer(successor) }
            ladders.follow(turn: lineup.turn, isShared: lineup.isShared)
            guard lineup.current != nil, let music else { return }
            warmUpOnce()

            // Standard Metal frame: record GPU work into a command buffer,
            // schedule the drawable (the screen surface) for presentation,
            // and commit. `commit` is asynchronous — the CPU moves on while
            // the GPU renders.
            guard let commandBuffer = context.queue.makeCommandBuffer() else { return }
            lineup.draw(into: canvas, commandBuffer: commandBuffer) { act, target in
                let uniforms = composer.uniforms(
                    tuning: appState.settings.tuning(for: act.descriptor),
                    descriptor: act.descriptor,
                    resolution: SIMD2(Float(target.width), Float(target.height)),
                    sinceBuild: Float(now - act.enteredAt))
                act.visualizer.draw(
                    VisualizerFrame(
                        target: target, commandBuffer: commandBuffer, uniforms: uniforms, snapshot: snapshot,
                        music: music))
            }
            let drawable = view.currentDrawable
            if let drawable {
                canvasTime.glass.watch(drawable, drawnAt: now)
                commandBuffer.present(drawable)
            }
            // Asked only now, because getting a drawable can take most of a
            // refresh, and that time counts toward finishing the last frame.
            let late = unfinished.last.map { $0.status.rawValue < Self.finished } ?? false
            unfinished.append(commandBuffer)
            let ready = CACurrentMediaTime()
            let period = tick * Double(pace.ticks)
            // A crossfade is over before a smaller canvas could help it. The seconds
            // in which the next one draws along do count, see `RenderScaleLadders`.
            if lineup.fade == nil {
                ladders.record(
                    at: view.preferredFramesPerSecond, interval: interval, lastDraw: lastDraw, late: late,
                    period: period)
            }
            // Waiting for a drawable that never came says nothing about the display.
            if drawable != nil {
                backlog.record(waited: ready - now, late: late, period: period)
                pace.record(at: ready, waited: ready - now, late: late, tick: tick)
            }
            commandBuffer.commit()
        }

        /// Lets go of the frames the GPU is done with, and says whether one of them was
        /// lost.
        private func takeFinishedFrames() -> Bool {
            // All of them, and not just the last: a hang takes seconds to end,
            // and until then its frames look like any that are still waiting.
            let done = Array(unfinished.prefix { $0.status.rawValue >= Self.finished })
            unfinished.removeFirst(done.count)
            return done.contains { $0.status == .error }
        }

        /// Has the shaders of the others compiled as soon as the first visualizer is on
        /// the canvas, so that none of them has to be waited for later.
        private func warmUpOnce() {
            guard !hasWarmedUp else { return }
            hasWarmedUp = true
            let others = VisualizerRegistry.shared.all.filter { $0.id != lineup.current?.id }
            Task { await workshop.warmUp(others.map(\.make)) }
        }

        /// Match the display — including 120 Hz ProMotion panels — while audio
        /// is actually playing, and back off hard when it isn't. How far is up to
        /// `CanvasPower`.
        private func updateFrameRate(_ view: MTKView) {
            let displayMax = view.window?.screen?.maximumFramesPerSecond ?? 60
            canvasTime.glass.follow(refresh: 1 / Double(displayMax))
            let wanted = CanvasPower.frameRate(
                displayMax: displayMax, isActive: NSApp.isActive, isLive: appState.isLive,
                silence: CACurrentMediaTime() - lastSound, isFading: lineup.fade != nil)
            if view.preferredFramesPerSecond != wanted {
                view.preferredFramesPerSecond = wanted
                // The GPU's clock takes a moment to follow, so the first
                // window at a new rate is a whole one.
                lastScaleCheck = CACurrentMediaTime()
            }
            let setting = (wanted, ProcessInfo.processInfo.isLowPowerModeEnabled, view.bounds.size)
            if setting != paceSetting {
                paceSetting = setting
                findOutPace()
            }
        }

        /// Lets the adaptive-resolution ladder act on the frames since it last
        /// did, once every half second. The decision itself is
        /// `RenderScaleLadder`.
        private func adaptResolution(_ view: MTKView) {
            let now = CACurrentMediaTime()
            guard now - lastScaleCheck >= 0.5 else { return }
            lastScaleCheck = now
            ladders.adjust(at: view.preferredFramesPerSecond)
        }

        /// Seconds between the frames MTKView asks for, which is a whole number
        /// of its timer's ticks.
        private func refreshPeriod(of view: MTKView) -> Double {
            if timerRate == nil {
                let key = NSDeviceDescriptionKey("NSScreenNumber")
                let screen = NSScreen.screens.first {
                    $0.deviceDescription[key] as? CGDirectDisplayID == timerDisplay
                }
                timerRate = Double((screen ?? view.window?.screen)?.maximumFramesPerSecond ?? 60)
            }
            let rate = timerRate ?? 60
            return (rate / Double(max(view.preferredFramesPerSecond, 1))).rounded(.up) / rate
        }

        /// Keeps the drawable at (view bounds × backing scale × panel scale ×
        /// render scale). `autoResizeDrawable` is off, so nothing else writes
        /// `drawableSize`; run every frame, this also covers live resize and
        /// the window moving to a display with a different backing scale.
        /// The shaders need no cooperation — `uniforms.resolution` is derived
        /// from `drawableSize`, so aspect math stays correct automatically.
        private func updateDrawableSize(_ view: MTKView) {
            let backingScale =
                view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            if panelScale == nil, let screen = view.window?.screen {
                panelScale = PanelPixels.scale(of: screen)
            }
            // Not in the middle of a crossfade, which would need all its textures
            // made anew.
            if lineup.fade == nil { renderScale = ladders.scale(at: view.preferredFramesPerSecond) }
            let scale = backingScale * (panelScale ?? 1) * renderScale
            let target = CGSize(
                width: (view.bounds.width * scale).rounded(),
                height: (view.bounds.height * scale).rounded())
            guard target.width >= 1, target.height >= 1 else { return }
            if view.drawableSize != target {
                view.drawableSize = target
            }
        }
    }
}

/// Shown instead of the canvas when this Mac has no usable Metal device.
/// Rare on real hardware, plausible in a VM — and infinitely better than the
/// launch crash this replaces.
struct MetalUnavailableView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Metal is unavailable on this Mac")
                .font(.title3.weight(.semibold))
            Text(
                "Synesthia draws on the graphics card, and this system offers no Metal device to draw with. That usually means it is running in a virtual machine without graphics acceleration."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .foregroundStyle(.white)
    }
}
