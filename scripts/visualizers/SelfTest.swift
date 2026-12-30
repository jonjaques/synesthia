import Foundation

/// Whether the checks still tell a strobe from a pulse, and a pulse on the beat from one beside it.
enum SelfTest {
    static func passes() throws -> Bool {
        Voice.quietOthers()
        // Before the wait, or somebody may compile other shaders in the meantime.
        let studio = try Studio()
        if MachineLock.isTaken() { Voice.say(MachineLock.taken) }
        try MachineLock.take()
        var (passes, isDisturbed) = (true, false)
        for control in Controls.all {
            let examiner = Examiner(control.descriptor, studio: studio) { _ in }
            let seen = try examiner.watch(Passage.all[0], 960, 600, .clock)
            var wrong: [String] = []
            for count in FlashCount.allCases {
                let sees = seen.flashing[count]! > Examiner.flashing
                if sees != control.flashes.contains(count) {
                    wrong.append("\(sees ? "must not" : "has to") fail for its flashing \(count.rawValue)")
                }
            }
            let isDetected = seen.detected > Examiner.detected
            if seen.isDisturbed {
                isDisturbed = true
            } else if let expected = control.isDetected, isDetected != expected {
                wrong.append("\(isDetected ? "must not" : "has to") fail by macOS's detector")
            }
            let beat: Control.Beat = !seen.isOnBeat ? .weak : seen.isInTime ? .ok : .off
            if let expected = control.beat, beat != expected {
                wrong.append("has to pass as one that \(expected.rawValue)")
            }
            passes = passes && wrong.isEmpty
            let name = control.id.padding(toLength: 21, withPad: " ", startingAt: 0)
            let flashing = FlashCount.allCases.filter { seen.flashing[$0]! > 0 }
                .map { String(format: "%.0f%% %@", seen.flashing[$0]! * 100, $0.rawValue) }
                .joined(separator: ", ")
            let numbers = String(
                format: "beat share %.2f, %+.0f ms, macOS %.0f of 100, flashing ", seen.share,
                seen.lag * 1000,
                seen.detected)
            Voice.say(
                "\(wrong.isEmpty ? "ok   " : "WRONG") \(name)\(numbers)\(flashing.isEmpty ? "0%" : flashing)")
            for wrong in wrong { Voice.say("        \(wrong)") }
        }
        if passes, isDisturbed {
            Voice.say("Something else used the GPU, so macOS's detector wasn't checked. Run it again.")
        } else {
            Voice.say(passes ? "The checks can be trusted." : "The checks are broken.")
        }
        return passes && !isDisturbed
    }
}
