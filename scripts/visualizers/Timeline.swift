import Dispatch
import Foundation

/// Where the music is at every moment of a test song, as `FrameComposer` gets it from the app.
nonisolated struct Timeline {
    enum Kind: Hashable {
        /// The song is heard for the first time. The app's own listener and `SongFollower` say where the music is, and
        /// the stored Readings are what they go by. A Pulse is as strong as the energy lets it be.
        case clock
        /// The same with every Pulse as strong as any can get. Another song may have that much energy all the way
        /// through, so flashing is looked for here.
        case strongest
        /// The song has a Song Map. The next Drop is known, and a Build gets to 1, which without a map it never does.
        case map
        /// The same with every Pulse as strong as any can get.
        case strongestWithMap
        /// The same as `strongest`, and no Drop has a Build before it. None of the test songs has such a Drop, but any
        /// whose bass first comes in after a while does, as long as nobody has a map of it: a Build is the bass staying
        /// away, and what was never there can't.
        case strongestWithoutBuild
        /// The same as `strongest`, and every Build only gets as far as this before its Drop. Four bars are the least
        /// that a First Play takes for one, and it says 0.33 after them at 100 beats a minute and 0.22 at 160. The
        /// test songs have none under 0.34.
        case strongestWithShortBuild(Double)
        /// The app's own `SongClock` as a shipped build has it for system audio, where only the Hits lead.
        case hits
    }

    /// 120 a second, which has the moments of every frame rate that is looked at.
    private static let rate = 120.0
    /// The first of them is at 0.
    private let steps: [SongMoment]

    /// Nobody listens, so only the Hits count.
    init(hits hearing: Hearing, seconds: Double) {
        let clock = SongClock(source: .systemAudio, playerIntegration: false, dimsFlashing: { false })
        steps = (0..<Int(seconds * Self.rate)).map { step in
            let time = Double(step) / Self.rate
            return clock.advance(to: time, hearing: hearing.snapshot(at: time))
        }
    }

    /// Plays the whole song through the app's own code, without a wait. Two of them come out the same to the last bit,
    /// because every Reading is one that was stored, and is there at the same moment of the song each time.
    init(
        _ sound: [Float], rate: Double, readings: [StoredReading], map: SongMap? = nil, hearing: Hearing
    ) {
        nonisolated(unsafe) var moments: [SongMoment] = []
        let done = DispatchSemaphore(value: 0)
        // The song has to wait for its Readings and this tool for nobody, so it goes to another thread.
        Task.detached {
            moments = await SongRehearsal(
                sound, rate: rate, readings: readings, map: map, fps: Self.rate,
                snapshot: hearing.snapshot
            ).moments
            done.signal()
        }
        done.wait()
        // The first of those comes one step after the start.
        steps = [moments[0]] + moments
    }

    private init(steps: [SongMoment]) { self.steps = steps }

    /// The same song with all the energy that there can be in its Pulses.
    var strongest: Timeline {
        Timeline(
            steps: steps.map { step in
                var step = step
                if step.strength > 0 { step.strength = 1 }
                if step.pulseStrength > 0 { step.pulseStrength = 1 }
                return step
            })
    }

    var withoutBuilds: Timeline {
        Timeline(
            steps: steps.map { step in
                var step = step
                step.build = 0
                return step
            })
    }

    /// As if every break had begun later. A Build on a first play is always the same curve (`DropEar.build`).
    func withShortBuilds(upTo height: Double) -> Timeline {
        var steps = steps
        var begin = 0
        while let drop = steps.indices.dropFirst(begin + 1).first(where: {
            SongMoment.isDrop(steps[$0].sinceDrop, after: steps[$0 - 1].sinceDrop)
        }) {
            let full = steps[drop - 1].build
            let isLonger = full > height
            let later = isLonger ? (0.6 - height) / (0.6 - full) : 1
            for step in begin..<drop { steps[step].build = max(0.6 - later * (0.6 - steps[step].build), 0) }
            // It takes a moment to go.
            var last = full
            begin = drop
            while begin < steps.count, steps[begin].build > 0, steps[begin].build <= last {
                last = steps[begin].build
                steps[begin].build *= isLonger ? height / full : 1
                begin += 1
            }
        }
        return Timeline(steps: steps)
    }

    /// `lap` is how often the song has been over already. The Count goes on then, as it does in the app.
    func at(_ time: Double, lap: Int = 0) -> SongMoment {
        let last = steps[steps.count - 1]
        var step = steps[min(max(Int(time * Self.rate + 0.001), 0), steps.count - 1)]
        step.beats += Double(lap) * last.beats.rounded(.up)
        step.bar += lap * (last.bar + 1)
        step.section += lap * (last.section + 1)
        step.pulses += lap * last.pulses
        return step
    }

    static let silence = Timeline(hits: .silence, seconds: 20)
}
