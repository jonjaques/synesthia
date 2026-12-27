import Testing

/// Whether the score can tell a good clock from a bad one, with the cases of `scripts/songs/test_judge.py`.
struct SongJudgeTests {
    /// Drum and bass at 178 BPM, which the clock counts at half its tempo.
    private let beats = (0..<256).map { 0.4 + Double($0) * 60 / 178 }

    /// The lower of the two numbers.
    private func score(_ announced: [Double]) -> Double {
        SongJudge(announced: announced, true: beats).map { min($0.announcedAndRight, $0.found) } ?? 0
    }

    private func every(second offset: Int) -> [Double] {
        beats.enumerated().filter { $0.offset % 2 == offset }.map(\.element)
    }

    @Test func everyBeatAndEverySecondOneAreAsGood() {
        #expect(score(beats) == 1)
        #expect(score(every(second: 0)) == 1 && score(every(second: 1)) == 1)
        #expect(SongJudge(announced: beats, true: beats)?.isAtHalfTempo == false)
        #expect(SongJudge(announced: every(second: 1), true: beats)?.isAtHalfTempo == true)
    }

    /// All of its beats are true, and yet the picture that follows it stumbles.
    @Test func nowAndThenABeatInBetweenIsNot() {
        let some = beats.enumerated().filter { $0.offset % 2 == 0 || $0.offset % 8 == 1 }.map(\.element)
        #expect(abs(score(some) - 0.8) < 0.01)
    }

    @Test func changingItsMindHalfwayIsNot() {
        #expect(score(every(second: 0).prefix(64) + every(second: 1).suffix(64)) < 0.6)
        #expect(score(beats.prefix(128) + every(second: 0).suffix(64)) < 0.8)
    }

    @Test func guessingAndSayingTooLittleAreNot() {
        #expect(score(beats.flatMap { [$0, $0 + 0.17] }) < 0.6)
        #expect(score(beats.map { $0 + 0.04 }) == 0)
        #expect(score(beats.filter { $0 > 30 }) < 0.8)
        #expect(score([]) == 0)
    }
}
