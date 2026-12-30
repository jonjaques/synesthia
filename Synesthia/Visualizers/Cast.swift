/// Whom the Director can choose from, and how it chooses.
struct Cast {
    /// How many of the last ones it remembers.
    static let memory = 5

    let all: [VisualizerDescriptor]
    /// By id. One that this version doesn't know does no harm in either of them.
    var hidden: Set<String> = []
    var favorites: Set<String> = []
    /// From 1 to 12.
    let month: Int

    /// Whether the user and the calendar allow that this one comes on by itself.
    func allows(_ descriptor: VisualizerDescriptor) -> Bool {
        !hidden.contains(descriptor.id) && (descriptor.month ?? month) == month
    }

    func allows(_ id: String) -> Bool { all.contains { $0.id == id && allows($0) } }

    /// Who is on when the app opens. `picked` is the last one that somebody has picked by hand, and comes on again, also
    /// out of its season. Without one it is the first of those that may come on by themselves, or simply the first if
    /// none may.
    func opening(picked: String?) -> String {
        if let picked, all.contains(where: { $0.id == picked }) { return picked }
        return (all.first(where: allows) ?? all[0]).id
    }

    /// The one that follows the visualizer `current`, or nil if there is nobody else.
    ///
    /// `recent` has those that were on before that one, the newest last. `energy` is how much goes on in the music,
    /// and `dice` a number from 0 up to but not including 1.
    func next(after current: String, recent: [String], energy: Double, dice: Double) -> String? {
        var pool = all.filter { $0.id != current && allows($0) }
        // Three wishes, and the first of them matters most. One that nobody can fulfill is left out, and the others
        // still count.
        func prefer(_ wish: (VisualizerDescriptor) -> Bool) {
            let kept = pool.filter(wish)
            if !kept.isEmpty { pool = kept }
        }
        // With fewer than seven visualizers everybody has been on lately. Half of them still count then, or
        // the same one could come back all the time. All of them would mean the same order for ever.
        let spans = [Self.memory, pool.count / 2]
        let fresh = spans.lazy.map { span in pool.filter { !recent.suffix(span).contains($0.id) } }
        pool = fresh.first { !$0.isEmpty } ?? pool
        if all.contains(where: { $0.id == current && $0.isBright }) { prefer { !$0.isBright } }
        prefer { $0.energy.contains(min(max(energy, 0), 1)) }

        var left = dice * pool.reduce(0) { $0 + weight($1) }
        return pool.first {
            left -= weight($0)
            return left < 0
        }?.id ?? pool.last?.id
    }

    private func weight(_ descriptor: VisualizerDescriptor) -> Double {
        favorites.contains(descriptor.id) ? 2 : 1
    }
}
