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

/// Hosts an MTKView and forwards each frame to the currently selected visualizer.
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

    final class Coordinator: NSObject, MTKViewDelegate {
        let appState: AppState
        let context: MetalRenderContext

        /// The canvas's format, which visualizers build their last pass for.
        static let pixelFormat = MTLPixelFormat.bgra8Unorm

        /// Command buffers at or past this status are done, well or badly.
        private static let finished = MTLCommandBufferStatus.completed.rawValue

        private weak var view: MTKView?
        /// What is on the canvas, and which visualizer that is.
        private var visualizer: (any Visualizer)?
        private var visualizerID: String?
        /// The one being built to take its place. When that fails it stays set
        /// for another second, so a failure isn't retried on every frame.
        private var pendingID: String?
        /// Lets a build that somebody has since switched away from notice.
        private var buildCount = 0
        private lazy var workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: Coordinator.pixelFormat)
        private let startTime = CACurrentMediaTime()
        private var lastFrameTime = CACurrentMediaTime()
        /// The last refresh that `pace` let through, whether or not a frame was
        /// drawn for it, and how long that took.
        private var lastRefresh = CACurrentMediaTime()
        private var lastDraw = 0.0

        /// Cached because it is read every frame; refreshed from the workspace
        /// accessibility notification.
        private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        /// Builds each frame's uniforms, and keeps the little state that takes
        /// (last frame's envelopes, the counters, the Reduce Motion smoother).
        private var composer = FrameComposer()
        /// When the current visualizer was built, for the `intro` ramp.
        private var visualizerBuiltAt = CACurrentMediaTime()

        /// How much of the display's resolution to render at (see
        /// `adaptResolution`), by frame rate.
        private var ladders: [Int: RenderScaleLadder] = [:]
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
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(accessibilityChanged),
                name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil)
            // Selector-based observers are removed automatically when the
            // observer deallocates, so there is no deinit to write.
            updatePauseState()
        }

        @objc private func pacingChanged(_ note: Notification) {
            updatePauseState()
        }

        @objc private func screenChanged(_ note: Notification) {
            panelScale = nil
            timerRate = nil
            pace = DisplayPace()
        }

        @objc private func accessibilityChanged(_ note: Notification) {
            reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        /// Stop rendering entirely when no pixel we draw can be seen. Without
        /// this the view renders at full rate behind other windows and in the
        /// Dock — the classic laptop-fan complaint.
        private func updatePauseState() {
            guard let view, let window = view.window else { return }
            let visible = window.occlusionState.contains(.visible)
            let isPaused = !visible || window.isMiniaturized
            if view.isPaused, !isPaused { pace = DisplayPace() }
            view.isPaused = isPaused
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        /// Called by the MTKView once per display refresh. Each frame: ask for
        /// a new visualizer if the selection changed, gather the audio
        /// snapshot + tuning into a `VizUniforms`, let the current visualizer
        /// encode its drawing, then present.
        func draw(in view: MTKView) {
            let now = CACurrentMediaTime()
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
            switchVisualizerIfNeeded()
            guard let visualizer, let visualizerID,
                let descriptor = VisualizerRegistry.descriptor(id: visualizerID)
            else { return }

            // Frame delta, clamped so a hiccup (debugger pause, window drag)
            // doesn't produce one giant simulation step.
            let dt = Float(min(max(now - lastFrameTime, 0), 0.1))
            lastFrameTime = now

            let snapshot = appState.analyzer.latest()
            let uniforms = composer.compose(
                snapshot: snapshot,
                tuning: appState.settings.tuning(for: visualizerID),
                descriptor: descriptor,
                resolution: SIMD2(
                    Float(view.drawableSize.width),
                    Float(view.drawableSize.height)),
                time: Float(now - startTime),
                dt: dt,
                sinceBuild: Float(now - visualizerBuiltAt),
                reduceMotion: reduceMotion)

            // Standard Metal frame: record GPU work into a command buffer,
            // schedule the drawable (the screen surface) for presentation,
            // and commit. `commit` is asynchronous — the CPU moves on while
            // the GPU renders.
            guard let commandBuffer = context.queue.makeCommandBuffer() else { return }
            visualizer.draw(
                in: view, commandBuffer: commandBuffer,
                uniforms: uniforms, snapshot: snapshot)
            let drawable = view.currentDrawable
            if let drawable { commandBuffer.present(drawable) }
            // Asked only now, because getting a drawable can take most of a
            // refresh, and that time counts toward finishing the last frame.
            let late = unfinished.last.map { $0.status.rawValue < Self.finished } ?? false
            unfinished.append(commandBuffer)
            let ready = CACurrentMediaTime()
            let period = tick * Double(pace.ticks)
            ladders[view.preferredFramesPerSecond, default: RenderScaleLadder()]
                .record(interval: interval, lastDraw: lastDraw, late: late, period: period)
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
            visualizerID = nil
        }

        /// Visualizers are built lazily and torn down on switch; only the
        /// selected one holds GPU resources. The old one keeps drawing until
        /// the new one is ready.
        private func switchVisualizerIfNeeded() {
            let wantedID = appState.visualizerID
            guard wantedID != visualizerID else {
                // Picked and then un-picked while it was still being built.
                pendingID = nil
                return
            }
            guard wantedID != pendingID, let descriptor = VisualizerRegistry.descriptor(id: wantedID)
            else { return }
            pendingID = wantedID
            buildCount += 1
            let build = buildCount
            Task {
                let built = await workshop.build(descriptor.make)
                if built == nil { try? await Task.sleep(for: .seconds(1)) }
                guard pendingID == wantedID, build == buildCount else { return }
                pendingID = nil
                guard let built else { return }
                let isFirst = visualizer == nil
                visualizer = built
                visualizerID = wantedID
                hasLostFrame = false
                // Every visualizer has its own cost, so each starts at full size.
                ladders = [:]
                composer.visualizerChanged()
                visualizerBuiltAt = CACurrentMediaTime()
                if isFirst {
                    workshop.warmUp(VisualizerRegistry.all.filter { $0.id != wantedID }.map(\.make))
                }
            }
        }

        /// Match the display — including 120 Hz ProMotion panels — while audio
        /// is actually playing, and back off hard when it isn't. An idle or
        /// backgrounded window has nothing to say at 120 fps.
        private func updateFrameRate(_ view: MTKView) {
            let displayMax = view.window?.screen?.maximumFramesPerSecond ?? 60
            let wanted = NSApp.isActive && appState.isLive ? displayMax : min(30, displayMax)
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
            let renderScale = ladders[view.preferredFramesPerSecond]?.scale ?? 1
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
