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
    /// All shader functions, compiled at build time from Shaders.metal into
    /// the app's default library.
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
/// or to two of them while one fades into the other.
///
/// `MTKView` is MetalKit's AppKit view that owns the drawable surface and
/// calls its delegate once per display refresh; `NSViewRepresentable` is the
/// SwiftUI bridge that lets it sit inside the SwiftUI hierarchy. The
/// `Coordinator` is the long-lived object behind the value-type view struct —
/// it owns all the Metal machinery and acts as the MTKView's delegate.
///
/// This is the *pull* end of the audio pipeline: nothing pushes audio data at
/// the UI; every frame the coordinator asks the analyzer for the latest
/// snapshot and hands it to the visualizer.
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

        /// A visualizer that has been built, and what it takes to draw it.
        private struct Act {
            let descriptor: VisualizerDescriptor
            let visualizer: any Visualizer
            /// When its `intro` began. One that fades in from another has none.
            var enteredAt = -Double.infinity
            var id: String { descriptor.id }
        }
        /// What is on the canvas, and during a crossfade what is on its way out.
        private var current: Act?
        private var leaving: Act?
        private var fade: Crossfade?
        /// Nil until it is built, and then a switch is a cut.
        private var crossfader: CrossfadeRenderer?
        /// The one that comes next, built and waiting for its turn.
        private var ready: Act?
        /// The one being built. When that fails it stays set for another
        /// second, so a failure isn't retried on every frame.
        private var pendingID: String?
        /// Lets a build that somebody has since switched away from notice.
        private var buildCount = 0
        private var automaticSwitch = AutomaticSwitch()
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
        /// (last frame's envelopes, the counters, the Reduce Motion smoother).
        private var composer = FrameComposer()

        /// How much of the display's resolution to render at (see
        /// `adaptResolution`), by frame rate.
        private var ladders: [Int: RenderScaleLadder] = [:]
        /// What they last decided.
        private var renderScale: CGFloat = 1
        /// Keeps frames from queueing up in front of the display.
        private var backlog = FrameBacklog()
        /// Keeps the canvas from drawing more frames than the display takes.
        private var pace = DisplayPace()
        /// What that number can depend on. It is found out anew when any of it
        /// changes.
        private var paceSetting = (rate: 0, isLowPower: false, size: CGSize.zero)
        /// The frames the GPU hadn't finished when last asked, oldest first.
        private var unfinished: [any MTLCommandBuffer] = []
        /// Whether one of them was lost since the visualizer was built, and when
        /// that was last put right.
        private var hasLostFrame = false
        private var needsRebuild = false
        private var lastRepair = 0.0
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
            Task { crossfader = await workshop.build(CrossfadeRenderer.init) }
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
            pace = DisplayPace()
        }

        /// Stop rendering entirely when no pixel we draw can be seen. Without
        /// this the view renders at full rate behind other windows and in the
        /// Dock — the classic laptop-fan complaint.
        private func updatePauseState() {
            guard let view, view.window != nil else { return }
            let isPaused = !isInView(view)
            if view.isPaused, !isPaused { pace = DisplayPace() }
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
        /// the latest audio snapshot, see whether another visualizer is due,
        /// gather music + tuning into a `VizUniforms`, let the current visualizer
        /// (or the two of a crossfade) encode its drawing, then present.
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

            rebuildAfterLostFrame(now)

            // Frame delta, clamped so a hiccup (debugger pause, window drag)
            // doesn't produce one giant simulation step.
            let dt = min(max(now - lastFrameTime, 0), 0.1)
            lastFrameTime = now

            let snapshot = appState.analyzer.latest()
            if CanvasPower.isAudible(snapshot.loudness, from: appState.sourceKind) { lastSound = now }
            updateWatched(isVisible: true)
            composer.advance(
                snapshot: snapshot, time: Float(now - startTime), dt: Float(dt),
                reduceMotion: appState.reduceMotion)

            advanceFade(by: dt)
            switchVisualizerIfNeeded(now, preparing: switchAutomatically(after: dt))
            guard let current else { return }

            // Standard Metal frame: record GPU work into a command buffer,
            // schedule the drawable (the screen surface) for presentation,
            // and commit. `commit` is asynchronous — the CPU moves on while
            // the GPU renders.
            guard let commandBuffer = context.queue.makeCommandBuffer() else { return }
            func draw(_ act: Act, into target: FrameTarget) {
                act.visualizer.draw(
                    into: target, commandBuffer: commandBuffer,
                    uniforms: composer.uniforms(
                        tuning: appState.settings.tuning(for: act.id),
                        descriptor: act.descriptor,
                        resolution: SIMD2(Float(target.width), Float(target.height)),
                        sinceBuild: Float(now - act.enteredAt)),
                    snapshot: snapshot)
            }
            let canvas = FrameTarget(view)
            if let fade, let leaving, let crossfader,
                let targets = crossfader.targets(width: canvas.width, height: canvas.height)
            {
                draw(leaving, into: targets.leaving)
                draw(current, into: targets.arriving)
                crossfader.draw(fade, into: canvas, commandBuffer: commandBuffer)
            } else {
                draw(current, into: canvas)
            }
            let drawable = view.currentDrawable
            if let drawable { commandBuffer.present(drawable) }
            // Asked only now, because getting a drawable can take most of a
            // refresh, and that time counts toward finishing the last frame.
            let late = unfinished.last.map { $0.status.rawValue < Self.finished } ?? false
            unfinished.append(commandBuffer)
            let ready = CACurrentMediaTime()
            let period = tick * Double(pace.ticks)
            // A crossfade is over before a smaller canvas could help it, and what
            // two visualizers cost says nothing about one.
            if fade == nil {
                ladders[view.preferredFramesPerSecond, default: RenderScaleLadder()]
                    .record(interval: interval, lastDraw: lastDraw, late: late, period: period)
            }
            // Waiting for a drawable that never came says nothing about the display.
            if drawable != nil {
                backlog.record(waited: ready - now, late: late, period: period)
                pace.record(at: ready, waited: ready - now, late: late, tick: tick)
            }
            commandBuffer.commit()
        }

        /// When the GPU hangs, macOS throws away the frames it was given, and
        /// the hang can be another app's doing. A lost frame may have held a
        /// texture that is drawn once, or a simulation's first state. Nothing
        /// would draw those again, so the visualizer is built anew.
        private func rebuildAfterLostFrame(_ now: Double) {
            // All of them, and not just the last: a hang takes seconds to end,
            // and until then its frames look like any that are still waiting.
            let done = Array(unfinished.prefix { $0.status.rawValue >= Self.finished })
            unfinished.removeFirst(done.count)
            if done.contains(where: { $0.status == .error }) { hasLostFrame = true }
            // At most once a second, because after too many hangs macOS turns
            // down every frame of an app.
            guard hasLostFrame, now - lastRepair > 1 else { return }
            lastRepair = now
            needsRebuild = true
            // Whatever is on its way out has lost as much, and isn't worth
            // rebuilding.
            endFade()
        }

        /// Asks `AutomaticSwitch` about this frame. When it is time and the next
        /// one is ready, that becomes the selected visualizer, and
        /// `switchVisualizerIfNeeded` brings it in on this very frame, which is
        /// the one the kick landed on.
        ///
        /// Returns the one to build ahead of time, if it won't be long.
        private func switchAutomatically(after dt: Double) -> String? {
            let selected = appState.visualizerID
            // Not while the last switch is still under way, and not under the hand
            // of somebody in the options or in a menu, whose Reset and Palette are
            // about the visualizer on the canvas.
            guard selected == current?.id, fade == nil, !needsRebuild, !appState.isTuning,
                RunLoop.current.currentMode != .eventTracking
            else { return nil }
            switch automaticSwitch.advance(
                current: selected, hasBeatHit: composer.hasBeatHit, dt: dt,
                rules: appState.automaticSwitch.rules(reduceMotion: appState.reduceMotion))
            {
            case .stay:
                return nil
            case .prepare(let id):
                return id
            case .go(let id):
                if ready?.id == id { appState.switchAutomatically(to: id) }
                return id
            }
        }

        /// Gets the selected visualizer onto the canvas.
        ///
        /// Visualizers are built lazily, and only the selected one holds GPU
        /// resources. The exceptions are the one it takes over from, until the
        /// crossfade is over, and `upcoming`, which an automatic switch asks for a
        /// few seconds ahead. Until the new one is built, the old one goes on
        /// drawing as if nothing had happened.
        private func switchVisualizerIfNeeded(_ now: Double, preparing upcoming: String?) {
            let selected = appState.visualizerID
            guard selected != current?.id || needsRebuild else {
                if let upcoming {
                    build(upcoming)
                } else {
                    // Picked and then un-picked, or no longer due.
                    (ready, pendingID) = (nil, nil)
                }
                return
            }
            build(selected)
            guard var next = ready, next.id == selected else { return }
            // One at a time: see `Crossfade`.
            guard fade == nil else {
                fade?.finishSoon()
                return
            }
            ready = nil
            if let current, current.id != selected, crossfader != nil {
                leaving = current
                fade = Crossfade(isCalm: appState.reduceMotion)
            } else {
                next.enteredAt = now
                ladders = [:]
            }
            let isFirst = current == nil
            current = next
            (hasLostFrame, needsRebuild) = (false, false)
            if isFirst {
                workshop.warmUp(VisualizerRegistry.all.filter { $0.id != selected }.map(\.make))
            }
        }

        /// Has a visualizer built in the background, unless it is there or on its
        /// way already.
        private func build(_ id: String) {
            guard ready?.id != id, pendingID != id, let descriptor = VisualizerRegistry.descriptor(id: id)
            else { return }
            (ready, pendingID) = (nil, id)
            buildCount += 1
            let build = buildCount
            Task {
                let built = await workshop.build(descriptor.make)
                if built == nil { try? await Task.sleep(for: .seconds(1)) }
                guard pendingID == id, build == buildCount else { return }
                pendingID = nil
                if let built { ready = Act(descriptor: descriptor, visualizer: built) }
            }
        }

        private func advanceFade(by dt: Double) {
            fade?.advance(by: dt)
            if fade?.isOver == true { endFade() }
        }

        private func endFade() {
            guard fade != nil else { return }
            (fade, leaving) = (nil, nil)
            crossfader?.release()
            // Every visualizer has its own cost, so each starts at full size, but
            // only once it has the GPU to itself.
            ladders = [:]
        }

        /// Match the display — including 120 Hz ProMotion panels — while audio
        /// is actually playing, and back off hard when it isn't. How far is up to
        /// `CanvasPower`.
        private func updateFrameRate(_ view: MTKView) {
            let displayMax = view.window?.screen?.maximumFramesPerSecond ?? 60
            let wanted = CanvasPower.frameRate(
                displayMax: displayMax, isActive: NSApp.isActive, isLive: appState.isLive,
                silence: CACurrentMediaTime() - lastSound, isFading: fade != nil)
            if view.preferredFramesPerSecond != wanted {
                view.preferredFramesPerSecond = wanted
                // The GPU's clock takes a moment to follow, so the first
                // window at a new rate is a whole one.
                lastScaleCheck = CACurrentMediaTime()
            }
            let setting = (wanted, ProcessInfo.processInfo.isLowPowerModeEnabled, view.bounds.size)
            if setting != paceSetting {
                paceSetting = setting
                pace = DisplayPace()
            }
        }

        /// Lets the adaptive-resolution ladder act on the frames since it last
        /// did, once every half second. The decision itself is
        /// `RenderScaleLadder`.
        private func adaptResolution(_ view: MTKView) {
            let now = CACurrentMediaTime()
            guard now - lastScaleCheck >= 0.5 else { return }
            lastScaleCheck = now
            ladders[view.preferredFramesPerSecond]?.adjust()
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
            if fade == nil { renderScale = ladders[view.preferredFramesPerSecond]?.scale ?? 1 }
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
