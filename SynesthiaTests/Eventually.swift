import Testing

/// Waits for something that other threads bring about, and looks every few milliseconds whether they have.
///
/// The limit is only for what never happens, so it is far away. It goes by the clock and not by the number of looks:
/// on CI, tests that calculate can keep all of Swift's threads busy for a minute, while the main actor looks on and has
/// nothing else to do. Thousands of looks go by like that before the app gets to do what it was asked.
func eventually(
    _ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
    let limit = ContinuousClock.now + .seconds(300)
    while ContinuousClock.now < limit {
        if await condition() { return }
        // Fails at once in a test that has been canceled.
        guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { break }
    }
    if await condition() { return }
    Issue.record("this never came true", sourceLocation: sourceLocation)
}
